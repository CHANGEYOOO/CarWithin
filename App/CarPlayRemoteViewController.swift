import UIKit

/// A focus-based CarPlay remote that does not depend on Bluetooth volume events.
final class CarPlayRemoteViewController: UIViewController {
    private let send: (CarPlayControl) -> Void
    private let feedback = UISelectionFeedbackGenerator()
    private let attachPreview: ((UIView) -> Void)?
    private let detachPreview: ((UIView) -> Void)?
    private let preview = UIView()
    private let layout = UIStackView()
    private let content = UIStackView()
    private let controls = UIStackView()
    private let navigation = UIStackView()
    private let toolbar = UIStackView()
    private let toolbarSpacer = UIView()
    private var toolbarButtons: [UIButton] = []
    private var previewSizeConstraint: NSLayoutConstraint?
    private var isSideBySide: Bool?

    init(attachPreview: ((UIView) -> Void)? = nil,
         detachPreview: ((UIView) -> Void)? = nil,
         send: @escaping (CarPlayControl) -> Void) {
        self.attachPreview = attachPreview
        self.detachPreview = detachPreview
        self.send = send
        super.init(nibName: nil, bundle: nil)
        title = CWL("CarPlay 遥控器")
        navigationItem.largeTitleDisplayMode = .never
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        view.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 16, leading: 20, bottom: 16, trailing: 20)

        let pad = CarPlayGesturePad { [weak self] control in
            self?.perform(control)
        }
        pad.backgroundColor = .secondarySystemGroupedBackground
        pad.layer.cornerRadius = 24
        let instructions = UILabel()
        instructions.text = CWL("滑动移动焦点 · 轻点确认")
        instructions.font = .preferredFont(forTextStyle: .body)
        instructions.adjustsFontForContentSizeCategory = true
        instructions.textColor = .secondaryLabel
        instructions.textAlignment = .center
        instructions.numberOfLines = 0
        instructions.translatesAutoresizingMaskIntoConstraints = false
        pad.addSubview(instructions)
        NSLayoutConstraint.activate([
            instructions.centerYAnchor.constraint(equalTo: pad.centerYAnchor),
            instructions.leadingAnchor.constraint(equalTo: pad.leadingAnchor, constant: 16),
            instructions.trailingAnchor.constraint(equalTo: pad.trailingAnchor, constant: -16)
        ])

        [makeButton(.knobPrevious), makeButton(.select), makeButton(.knobNext)]
            .forEach { navigation.addArrangedSubview($0) }
        navigation.distribution = .fillEqually
        navigation.spacing = 8

        let back = makeButton(.back, prominent: true)
        let home = makeButton(.home)
        let system = UIStackView(arrangedSubviews: [back, home])
        system.spacing = 8
        NSLayoutConstraint.activate([
            back.widthAnchor.constraint(equalTo: home.widthAnchor, multiplier: 2),
            system.heightAnchor.constraint(greaterThanOrEqualToConstant: 64)
        ])
        [pad, navigation, system].forEach { controls.addArrangedSubview($0) }
        controls.axis = .vertical
        controls.spacing = 12
        if attachPreview != nil {
            preview.backgroundColor = .black
            preview.layer.cornerRadius = 16
            preview.clipsToBounds = true
            layout.addArrangedSubview(preview)
        }
        layout.addArrangedSubview(controls)
        layout.axis = .vertical
        layout.spacing = 12
        layout.translatesAutoresizingMaskIntoConstraints = false
        content.axis = .vertical
        content.spacing = 8
        if attachPreview != nil {
            toolbarButtons = [
                fullscreenButton(CWL("退出全屏"), icon: "xmark") { [weak self] in self?.dismiss(animated: true) },
                fullscreenButton(CWL("横竖屏"), icon: "rotate.right") { [weak self] in
                    (self?.navigationController as? CarPlayRemoteFullscreenNavigationController)?.toggleOrientation()
                }
            ]
            toolbarSpacer.isHidden = true
            toolbar.addArrangedSubview(toolbarSpacer)
            toolbarButtons.forEach { toolbar.addArrangedSubview($0) }
            toolbar.distribution = .fillEqually
            toolbar.spacing = 8
            content.addArrangedSubview(toolbar)
        }
        content.addArrangedSubview(layout)
        content.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(content)
        let usesFullscreenLayout = attachPreview != nil
        let area = usesFullscreenLayout ? view.safeAreaLayoutGuide : view.layoutMarginsGuide
        let edgePadding: CGFloat = usesFullscreenLayout ? 6 : 0
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: area.leadingAnchor, constant: edgePadding),
            content.trailingAnchor.constraint(equalTo: area.trailingAnchor, constant: -edgePadding),
            content.topAnchor.constraint(equalTo: area.topAnchor, constant: edgePadding),
            content.bottomAnchor.constraint(equalTo: area.bottomAnchor, constant: -edgePadding),
            pad.heightAnchor.constraint(greaterThanOrEqualToConstant: 60)
        ])
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        attachPreview?(preview)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        detachPreview?(preview)
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        guard attachPreview != nil else { return }
        let sideBySide = view.bounds.width > view.bounds.height
        guard sideBySide != isSideBySide else { return }
        isSideBySide = sideBySide
        previewSizeConstraint?.isActive = false
        toolbar.removeFromSuperview()
        toolbar.distribution = sideBySide ? .fill : .fillEqually
        toolbarSpacer.isHidden = !sideBySide
        for button in toolbarButtons {
            button.configuration?.title = sideBySide ? nil : button.accessibilityLabel
        }
        navigation.isHidden = sideBySide
        controls.spacing = sideBySide ? 6 : 12
        layout.spacing = sideBySide ? 8 : 12
        if sideBySide {
            controls.insertArrangedSubview(toolbar, at: 0)
        } else {
            content.insertArrangedSubview(toolbar, at: 0)
        }
        layout.axis = sideBySide ? .horizontal : .vertical
        let size = sideBySide
            ? preview.widthAnchor.constraint(equalTo: layout.widthAnchor, multiplier: 0.56)
            : preview.heightAnchor.constraint(equalTo: layout.heightAnchor, multiplier: 0.46)
        // Reserve the remaining width for controls even when the preview resists compression.
        size.priority = sideBySide ? .required : .defaultHigh
        size.isActive = true
        previewSizeConstraint = size
    }

    private func fullscreenButton(_ title: String, icon: String, action: @escaping () -> Void) -> UIButton {
        var configuration = UIButton.Configuration.tinted()
        configuration.title = title
        configuration.image = UIImage(systemName: icon)
        configuration.imagePadding = 6
        let button = UIButton(configuration: configuration, primaryAction: UIAction { _ in action() })
        button.accessibilityLabel = title
        button.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        button.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        return button
    }

    private func makeButton(_ control: CarPlayControl, prominent: Bool = false) -> UIButton {
        var configuration: UIButton.Configuration = prominent ? .filled() : .tinted()
        configuration.title = control.title
        configuration.image = UIImage(systemName: control.symbol)
        configuration.imagePadding = 6
        configuration.cornerStyle = .large
        let button = UIButton(configuration: configuration, primaryAction: UIAction { [weak self] _ in
            self?.perform(control)
        })
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
        return button
    }

    private func perform(_ control: CarPlayControl) {
        feedback.selectionChanged()
        send(control)
    }
}

private final class CarPlayGesturePad: UIView {
    private let send: (CarPlayControl) -> Void
    private var trackedTouch: UITouch?
    private var start = CGPoint.zero
    private var startTime: TimeInterval = 0
    private var maximumTravel: CGFloat = 0

    init(send: @escaping (CarPlayControl) -> Void) {
        self.send = send
        super.init(frame: .zero)
        isMultipleTouchEnabled = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard trackedTouch == nil, touches.count == 1, event?.touches(for: self)?.count == 1,
              let touch = touches.first else {
            trackedTouch = nil
            return
        }
        trackedTouch = touch
        start = touch.location(in: self)
        startTime = touch.timestamp
        maximumTravel = 0
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = trackedTouch, touches.contains(touch) else { return }
        for sample in event?.coalescedTouches(for: touch) ?? [touch] {
            _ = displacement(for: sample)
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = trackedTouch, touches.contains(touch) else { return }
        trackedTouch = nil
        let delta = displacement(for: touch)
        let horizontal = abs(delta.x) > abs(delta.y)
        let movement = horizontal ? delta.x : delta.y
        if abs(movement) >= 18 {
            send(horizontal
                ? (movement < 0 ? .knobPrevious : .knobNext)
                : (movement < 0 ? .focusUp : .focusDown))
        } else if maximumTravel <= 7, touch.timestamp - startTime <= 0.45,
                  bounds.contains(touch.location(in: self)) {
            send(.select)
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        trackedTouch = nil
    }

    private func displacement(for touch: UITouch) -> CGPoint {
        let location = touch.location(in: self)
        let delta = CGPoint(x: location.x - start.x, y: location.y - start.y)
        maximumTravel = max(maximumTravel, hypot(delta.x, delta.y))
        return delta
    }
}

final class CarPlayRemoteFullscreenNavigationController: UINavigationController {
    private var orientationMask: UIInterfaceOrientationMask = .all

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { orientationMask }
    override var shouldAutorotate: Bool { true }
    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        setNavigationBarHidden(true, animated: false)
    }

    fileprivate func toggleOrientation() {
        guard let scene = view.window?.windowScene else { return }
        let previous = orientationMask
        let isLandscape = view.bounds.width > view.bounds.height
        let requested: UIInterfaceOrientationMask = isLandscape ? .portrait : .landscape
        orientationMask = requested
        setNeedsUpdateOfSupportedInterfaceOrientations()
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: requested)) { [weak self] error in
            DispatchQueue.main.async {
                guard let self, self.orientationMask == requested, self.view.window != nil else { return }
                self.orientationMask = previous
                self.setNeedsUpdateOfSupportedInterfaceOrientations()
                let alert = UIAlertController(title: CWL("无法切换方向"), message: error.localizedDescription, preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: CWL("确定"), style: .default))
                self.present(alert, animated: true)
            }
        }
    }
}
