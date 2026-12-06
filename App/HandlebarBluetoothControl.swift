// SPDX-License-Identifier: AGPL-3.0-only
// The volume-channel mapping was contributed by XiAn-JackMa in CarWithin #103.
import AVFoundation
import MediaPlayer
import UIKit

@MainActor
final class HandlebarBluetoothControl {
    enum Mapping: Int, CaseIterable {
        case navigation = 0
        case siriHome = 2
        case custom = 3

        var title: String {
            switch self {
            case .navigation: CWL("经典")
            case .siriHome: CWL("Siri＋主页")
            case .custom: CWL("自定义")
            }
        }
    }

    enum Gesture: String, CaseIterable {
        case up, down, doubleUp, doubleDown, holdUp, holdDown

        var title: String {
            switch self {
            case .up: CWL("音量＋")
            case .down: CWL("音量－")
            case .doubleUp: CWL("双击音量＋")
            case .doubleDown: CWL("双击音量－")
            case .holdUp: CWL("长按音量＋")
            case .holdDown: CWL("长按音量－")
            }
        }
    }

    struct Actions: Equatable {
        var values: [Gesture: CarPlayControl]
        static let navigation = Self(values: [.up: .knobPrevious, .down: .knobNext, .doubleUp: .select, .doubleDown: .back])
        static let navigationHold = Self(values: [.up: .knobPrevious, .down: .knobNext, .holdUp: .select, .holdDown: .back])
        static let siriHome = Self(values: [.up: .siri, .down: .home])
        static let confirmBack = Self(values: [.up: .select, .down: .back])
    }

    var onControl: ((CarPlayControl) -> Void)?
    var onLog: ((String) -> Void)?
    var onDiagnosticsChanged: (() -> Void)?
    private(set) var volumeEventCount = 0
    private(set) var volumeRestoreEventCount = 0
    private(set) var lastVolumeEvent: String?
    private(set) var lastMappedAction: String?
    private var lastEventTime: TimeInterval?

    var diagnosticStatus: String {
        let output = audio.currentRoute.outputs.map(\.portName).joined(separator: "、")
        let listening = volumeObservation != nil && hasCurrentRoute ? "监听中" : "未监听"
        return "\(listening) · 音频输出：\(output.isEmpty ? "无" : output) · 音量 \(volumePercent(audio.outputVolume))%"
    }

    private func dispatch(_ control: CarPlayControl) {
        lastMappedAction = control.title
        onDiagnosticsChanged?()
        onControl?(control)
    }

    private struct VolumeWrite {
        let id = UUID()
        let from: Float
        let target: Float

        func matches(from old: Float, to new: Float) -> Bool {
            (target > from) == (new > old) && abs(new - target) < 0.022
        }
    }

    private let audio = AVAudioSession.sharedInstance()
    private var routeID: String?
    private var observationID = UUID()
    private var volumeView: MPVolumeView?
    private var anchor: Float?
    private var volumeWrite: VolumeWrite?
    private let boundaryStep: Float = 0.125
    private var volumeObservation: NSKeyValueObservation?
    private var siriProbe: Timer?
    private var siriProbeDeadline: TimeInterval = 0
    private var lastVolumeSample: Float?
    private var lastAudioState: String?
    private var actions: Actions = .navigation
    private struct PendingVolumeTap {
        let id: UUID
        let up: Bool
        let count: Int
        let work: DispatchWorkItem
    }
    private var pendingVolumeTap: PendingVolumeTap?
    private var trackCommandTargets: [(MPRemoteCommand, Any)] = []
    private var usesTrackCommands = false
    private var doubleTapWindow: TimeInterval = 0.28

    private func refreshTrackCommands() {
        trackCommandTargets.forEach { $0.0.removeTarget($0.1) }
        trackCommandTargets.removeAll()
        guard usesTrackCommands, hasCurrentRoute else { return }
        let center = MPRemoteCommandCenter.shared()
        for (command, gesture) in [(center.nextTrackCommand, Gesture.holdUp),
                                   (center.previousTrackCommand, Gesture.holdDown)] {
            guard let control = actions.values[gesture] else { continue }
            let session = observationID
            let target = command.addTarget { [weak self] _ in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.observationID == session, self.usesTrackCommands,
                          self.hasCurrentRoute, self.actions.values[gesture] == control else { return }
                    self.onLog?("车把媒体指令：\(gesture.title)")
                    self.dispatch(control)
                }
                return .success
            }
            trackCommandTargets.append((command, target))
        }
    }

    func update(volume: Bool, actions: Actions, restoreVolume: Bool, useTrackCommands: Bool, doubleTapWindow: TimeInterval, host: UIView) {
        defer { onDiagnosticsChanged?() }
        let mappingChanged = self.actions != actions || usesTrackCommands != useTrackCommands
        if mappingChanged || self.doubleTapWindow != doubleTapWindow {
            pendingVolumeTap?.work.cancel()
            pendingVolumeTap = nil
            self.actions = actions
            self.doubleTapWindow = doubleTapWindow
        }
        guard volume else { stop(); return }
        let outputs = audio.currentRoute.outputs
        let route = outputs.first {
            $0.portType == .bluetoothA2DP || $0.portType == .bluetoothHFP || $0.portType == .bluetoothLE
        }
        if route == nil, siriProbe != nil {
            clearVolumeRestore()
            logSiriAudioState()
            return
        }
        if routeID != route?.uid {
            if siriProbe != nil {
                clearVolumeRestore()
                pendingVolumeTap?.work.cancel()
                pendingVolumeTap = nil
                lastVolumeSample = audio.outputVolume
            } else {
                stop(resetDiagnostics: false)
            }
            routeID = route?.uid
        }
        guard routeID != nil else { return }

        if volumeObservation == nil {
            let observationID = UUID()
            self.observationID = observationID
            volumeObservation = audio.observe(\.outputVolume, options: [.old, .new]) { [weak self] _, change in
                guard let old = change.oldValue, let new = change.newValue, abs(new - old) > 0.004 else { return }
                DispatchQueue.main.async {
                    guard let self, self.observationID == observationID,
                          self.hasCurrentRoute || self.siriProbe != nil else { return }
                    if self.siriProbe != nil {
                        // Polling and KVO can report the same change. Sample the live value once.
                        self.logSiriAudioState()
                        self.sampleSiriVolume(source: "KVO")
                    } else {
                        self.volumeChanged(from: old, to: new)
                    }
                }
            }
        }
        if mappingChanged || usesTrackCommands != useTrackCommands {
            usesTrackCommands = useTrackCommands
            refreshTrackCommands()
        }
        guard restoreVolume else {
            clearVolumeRestore()
            return
        }
        if volumeView == nil {
            let view = MPVolumeView(frame: CGRect(x: -300, y: -300, width: 120, height: 30))
            view.showsRouteButton = false
            view.isUserInteractionEnabled = false
            view.accessibilityElementsHidden = true
            host.addSubview(view)
            volumeView = view
        }
        if anchor == nil {
            let current = audio.outputVolume
            anchor = interiorVolume(current)
            if let anchor, anchor != current { restore(to: anchor) }
        }
    }

    /// Retain the already-enabled Bluetooth listener through Siri's temporary audio changes.
    func siriRequested() {
        guard volumeObservation != nil, hasCurrentRoute else { return }
        siriProbeDeadline = ProcessInfo.processInfo.systemUptime + 15
        lastVolumeSample = audio.outputVolume
        lastAudioState = nil
        logSiriAudioState()
        guard siriProbe == nil else { return }
        let timer = Timer(timeInterval: 0.15, repeats: true) { [weak self] _ in
            self?.pollSiriVolume()
        }
        siriProbe = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func pollSiriVolume() {
        guard ProcessInfo.processInfo.systemUptime < siriProbeDeadline else {
            endSiriProbe()
            if !hasCurrentRoute { stop() }
            return
        }
        logSiriAudioState()
        sampleSiriVolume(source: "采样")
    }

    private func endSiriProbe() {
        siriProbe?.invalidate()
        siriProbe = nil
        lastAudioState = nil
        lastVolumeSample = nil
    }

    private func logSiriAudioState() {
        let route = audio.currentRoute
        let output = route.outputs.map { $0.portType.rawValue }.joined(separator: ",")
        let input = route.inputs.map { $0.portType.rawValue }.joined(separator: ",")
        let state = "输出=\(output) 输入=\(input) 类别=\(audio.category.rawValue) 模式=\(audio.mode.rawValue)"
        guard state != lastAudioState else { return }
        lastAudioState = state
        let volume = audio.outputVolume
        lastVolumeSample = volume
        onLog?("Siri 车把音频：\(state)，音量 \(volumePercent(volume))%")
    }

    private func sampleSiriVolume(source: String) {
        let current = audio.outputVolume
        guard let old = lastVolumeSample else { lastVolumeSample = current; return }
        guard abs(current - old) > 0.004 else { return }
        lastVolumeSample = current
        // On the transient route, don't rewrite Siri's volume or dispatch unrelated controls.
        if !hasCurrentRoute {
            onLog?("Siri 车把音量变化（\(source)）：\(volumePercent(old))% → \(volumePercent(current))%，临时路由")
            let control = actions.values[current > old ? .up : .down]
            if control == .home || control == .back, let control { onControl?(control) }
            return
        }
        if volumeWrite?.matches(from: old, to: current) != true {
            onLog?("Siri 车把音量变化（\(source)）：\(volumePercent(old))% → \(volumePercent(current))%")
        }
        volumeChanged(from: old, to: current)
    }

    private func volumePercent(_ value: Float) -> Int {
        Int((100 * value).rounded())
    }

    func stop(resetDiagnostics: Bool = true) {
        usesTrackCommands = false
        refreshTrackCommands()
        endSiriProbe()
        routeID = nil
        observationID = UUID()
        clearVolumeRestore()
        volumeObservation?.invalidate()
        volumeObservation = nil
        pendingVolumeTap?.work.cancel()
        pendingVolumeTap = nil
        if resetDiagnostics {
            volumeEventCount = 0
            volumeRestoreEventCount = 0
            lastVolumeEvent = nil
            lastMappedAction = nil
        }
        lastEventTime = nil
        onDiagnosticsChanged?()
    }

    private var hasCurrentRoute: Bool {
        guard let routeID else { return false }
        return audio.currentRoute.outputs.contains { $0.uid == routeID }
    }

    private func clearVolumeRestore() {
        anchor = nil
        volumeWrite = nil
        volumeView?.removeFromSuperview()
        volumeView = nil
    }

    private func interiorVolume(_ value: Float) -> Float {
        if value <= 0.004 { return boundaryStep }
        if value >= 0.996 { return 1 - boundaryStep }
        return value
    }

    private func volumeChanged(from old: Float, to new: Float) {
        if let write = volumeWrite, write.matches(from: old, to: new) {
            anchor = new
            volumeWrite = nil
            volumeRestoreEventCount += 1
            onDiagnosticsChanged?()
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        let interval = lastEventTime.map { " · 间隔 \(Int((now - $0) * 1_000)) ms" } ?? ""
        lastEventTime = now
        volumeEventCount += 1
        lastVolumeEvent = "\(new > old ? "音量＋" : "音量－") · \(volumePercent(old))% → \(volumePercent(new))%\(interval)"
        onDiagnosticsChanged?()
        if let anchor { restore(to: anchor) }
        handleVolumeTap(up: new > old)
    }

    private func restore(to target: Float) {
        let current = audio.outputVolume
        guard abs(current - target) > 0.004 else { return }
        let write = VolumeWrite(from: current, target: target)
        volumeWrite = write
        if !tds_set_system_volume(target) {
            writeThroughVolumeView(target)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { [weak self] in
            guard let self, self.hasCurrentRoute, self.volumeWrite?.id == write.id else { return }
            if abs(self.audio.outputVolume - target) >= 0.022 {
                self.writeThroughVolumeView(target)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.24) { [weak self] in
                guard let self, self.volumeWrite?.id == write.id else { return }
                self.volumeWrite = nil
                if abs(self.audio.outputVolume - target) >= 0.022 {
                    self.onLog?("车把音量键：系统未应用音量拨回")
                }
            }
        }
    }

    private func writeThroughVolumeView(_ target: Float) {
        guard let volumeView, let slider = findSlider(in: volumeView) else { return }
        slider.setValue(target, animated: false)
        slider.sendActions(for: .touchUpInside)
    }

    private func findSlider(in view: UIView) -> UISlider? {
        (view as? UISlider) ?? view.subviews.lazy.compactMap { self.findSlider(in: $0) }.first
    }

    private func handleVolumeTap(up: Bool) {
        let single = actions.values[up ? .up : .down]
        let double = actions.values[up ? .doubleUp : .doubleDown]
        let hold = usesTrackCommands ? nil : actions.values[up ? .holdUp : .holdDown]
        var count = 1
        if let previous = pendingVolumeTap {
            previous.work.cancel()
            pendingVolumeTap = nil
            if previous.up == up {
                if hold != nil {
                    count = previous.count + 1
                } else if let double {
                    dispatch(double)
                    return
                }
            } else if previous.count < 3,
                      let previousSingle = actions.values[previous.up ? .up : .down] {
                dispatch(previousSingle)
            }
        }
        guard hold != nil || double != nil else {
            if let single { dispatch(single) }
            return
        }
        // iOS volume observation supplies changes only. Use a burst of repeats
        // as evidence of a hold, then suppress further repeats until it goes quiet.
        let id = UUID()
        let fireSingleWhenQuiet = count < 3
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.pendingVolumeTap?.id == id else { return }
            self.pendingVolumeTap = nil
            if fireSingleWhenQuiet, self.hasCurrentRoute, let single { self.dispatch(single) }
        }
        pendingVolumeTap = PendingVolumeTap(id: id, up: up, count: count, work: work)
        let interval = hold == nil ? doubleTapWindow : (count == 1 ? 0.55 : 0.35)
        DispatchQueue.main.asyncAfter(deadline: .now() + interval, execute: work)
        if count == 3, let hold {
            onLog?("车把按键：识别到\(up ? Gesture.holdUp.title : Gesture.holdDown.title)")
            dispatch(hold)
        }
    }
}
