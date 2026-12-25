import UIKit

// MARK: - Mirsa Multitask: handle, switcher and edge gestures (UIKit)
//
// Written from scratch for Mirsa. Drawn in a separate pass-through window above the
// container app. The container stays full screen with no dock or title bar: this
// window adds only the small glass handle, and the switcher while it is open. The
// window is never made key, so the app keeps its keyboard, focus and status bar.

extension UIColor {
    convenience init(mtHex hex: UInt32, alpha: Double = 1) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: CGFloat(alpha))
    }
}

/// Liquid Glass on iOS 26 (a material blur before, and for Classic / Reduce Transparency).
@MainActor
enum MTGlass {
    static func makeView(style: MTThemeStyle, clear: Bool, interactive: Bool) -> UIVisualEffectView {
        if !UIAccessibility.isReduceTransparencyEnabled, style.usesNativeGlass {
            #if compiler(>=6.2)
            if #available(iOS 26.0, *) {
                let glass = UIGlassEffect(style: clear ? .clear : .regular)
                glass.isInteractive = interactive
                glass.tintColor = UIColor(mtHex: style.glassTintHex, alpha: style.glassTintAlpha)
                return UIVisualEffectView(effect: glass)
            }
            #endif
        }
        let blur: UIBlurEffect.Style = style.isLight ? .systemUltraThinMaterialLight : .systemUltraThinMaterialDark
        let view = UIVisualEffectView(effect: UIAccessibility.isReduceTransparencyEnabled ? nil : UIBlurEffect(style: blur))
        let solid = UIAccessibility.isReduceTransparencyEnabled || !style.usesNativeGlass
        view.contentView.backgroundColor = UIColor(mtHex: style.glassTintHex, alpha: solid ? 0.85 : style.glassTintAlpha + 0.1)
        return view
    }
}

private extension CGPoint { var mt: MTPoint { MTPoint(x: Double(x), y: Double(y)) } }
private extension CGSize { var mt: MTSize { MTSize(width: Double(width), height: Double(height)) } }
private extension UIEdgeInsets { var mt: MTInsets { MTInsets(top: Double(top), left: Double(left), bottom: Double(bottom), right: Double(right)) } }

/// Touches that land on nothing of ours go straight through to the container app.
final class MTPassthroughWindow: UIWindow {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        if hit === self || hit === rootViewController?.view { return nil }
        return hit
    }
}

/// Marker type so a window never gets two of our recognisers.
final class MTEdgePanRecognizer: UIPanGestureRecognizer {}

@MainActor
final class MTOverlay {
    private(set) static var shared: MTOverlay?
    let window: MTPassthroughWindow
    let controller: MTOverlayController

    static func install(in scene: UIWindowScene) {
        guard shared == nil, let context = MirsaMultitaskGuest.context, let store = MirsaMultitaskGuest.store else { return }
        shared = MTOverlay(scene: scene, context: context, store: store)
    }

    private init(scene: UIWindowScene, context: MTHostContext, store: MTStateStore) {
        window = MTPassthroughWindow(windowScene: scene)
        window.windowLevel = UIWindow.Level(rawValue: UIWindow.Level.alert.rawValue + 20)
        window.backgroundColor = .clear
        controller = MTOverlayController(context: context, store: store)
        window.rootViewController = controller
        window.isHidden = false // never makeKey: the container keeps keyboard and focus
        controller.didInstall()
    }
}

@MainActor
final class MTOverlayController: UIViewController, UIGestureRecognizerDelegate {
    private let context: MTHostContext
    private let store: MTStateStore
    private var machine: MTSwitcher
    private var handlePosition: MTHandlePosition
    private let handle = MTHandleView()
    private var switcher: MTSwitcherView?
    private var liveTimer: Timer?
    private var keyObserver: NSObjectProtocol?
    private var language: MTLanguage { context.language }

    private static let handleLength: CGFloat = 64
    private static let handleThickness: CGFloat = 7
    private static let handleTouch: CGFloat = 44

    init(context: MTHostContext, store: MTStateStore) {
        self.context = context
        self.store = store
        let state = store.load()
        machine = MTSwitcher(recents: state.recents, currentAppID: context.appID, shelf: state.shelf)
        handlePosition = context.handle
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // MARK: Status bar and system gestures follow the container app

    private var guestWindows: [UIWindow] {
        (view.window?.windowScene?.windows ?? []).filter { !($0 is MTPassthroughWindow) && !$0.isHidden }
    }
    private var guestKeyWindow: UIWindow? { guestWindows.first(where: \.isKeyWindow) ?? guestWindows.first }
    private var guestTopController: UIViewController? {
        var vc = guestKeyWindow?.rootViewController
        while let presented = vc?.presentedViewController { vc = presented }
        return vc
    }
    override var prefersStatusBarHidden: Bool { switcher != nil ? false : (guestTopController?.prefersStatusBarHidden ?? false) }
    override var preferredStatusBarStyle: UIStatusBarStyle {
        switcher != nil ? (context.style.isLight ? .darkContent : .lightContent) : (guestTopController?.preferredStatusBarStyle ?? .default)
    }
    /// The first swipe from the bottom edge reaches Mirsa (switcher); a second one goes Home.
    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { .bottom }
    override var prefersHomeIndicatorAutoHidden: Bool { guestTopController?.prefersHomeIndicatorAutoHidden ?? false }

    // MARK: Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        handle.configure(style: context.style, language: language)
        handle.onTap = { [weak self] in self?.send(.open) }
        handle.onDragEnded = { [weak self] center in self?.handleDropped(at: center) }
        view.addSubview(handle)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if !handle.isDragging { placeHandle(animated: false) }
        switcher?.frame = view.bounds
    }

    func didInstall() {
        attachEdgeGestures()
        keyObserver = NotificationCenter.default.addObserver(forName: UIWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.attachEdgeGestures() }
        }
        setNeedsUpdateOfScreenEdgesDeferringSystemGestures()
        showLaunchCoverIfHandedOver()
        // Preload the app a quick switch would open next (executable only, low priority).
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let next = self.machine.recents.quickSwitchTarget(current: self.context.appID)
                MTGuestFastSwitch.prewarmLikelyNext(next.map { [$0] } ?? [], context: self.context)
            }
        }
        if let record = MirsaMultitaskGuest.pendingRestore {
            MirsaMultitaskGuest.pendingRestore = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                MainActor.assumeIsolated { self?.applyRestore(record) }
            }
        }
    }

    // MARK: Fast switch cover

    private var launchCover: MTGuestLaunchCover?

    /// The host handed this app over from a switch: its last frame stays on top until
    /// the app drew its first frames, then fades. Only Mirsa's own snapshot is read.
    private func showLaunchCoverIfHandedOver() {
        guard let cover = MTGuestFastSwitch.cover, cover.appID == context.appID else { return }
        MTGuestFastSwitch.cover = nil
        let image = store.snapshotURL(appID: context.appID).flatMap { UIImage(contentsOfFile: $0.path) }
        let launch = MTGuestLaunchCover(guestWindows: { [weak self] in self?.guestWindows ?? [] },
                                        onFinished: { [weak self] in self?.launchCover = nil })
        launchCover = launch
        launch.show(in: view, snapshot: image, name: context.appName, language: language, style: context.style)
    }

    // MARK: Handle

    private func placeHandle(animated: Bool) {
        let vertical = handlePosition.edge.isVertical
        let visual = vertical ? CGSize(width: Self.handleThickness, height: Self.handleLength)
                              : CGSize(width: Self.handleLength, height: Self.handleThickness)
        let touch = vertical ? CGSize(width: Self.handleTouch, height: Self.handleLength + 24)
                             : CGSize(width: Self.handleLength + 24, height: Self.handleTouch)
        let c = handlePosition.center(in: view.bounds.size.mt, safe: view.safeAreaInsets.mt,
                                      length: Double(Self.handleLength), thickness: Double(Self.handleThickness))
        let apply = {
            self.handle.bounds = CGRect(origin: .zero, size: touch)
            self.handle.center = CGPoint(x: c.x, y: c.y)
            self.handle.setPill(size: visual)
        }
        if animated {
            UIView.animate(withDuration: 0.35, delay: 0, usingSpringWithDamping: 0.78, initialSpringVelocity: 0.4, options: [.allowUserInteraction], animations: apply)
        } else { apply() }
    }

    private func handleDropped(at center: CGPoint) {
        handlePosition = MTHandlePosition.snap(center: center.mt, in: view.bounds.size.mt, safe: view.safeAreaInsets.mt)
        placeHandle(animated: true)
        let position = handlePosition
        // Inside a container, defaults belong to the guest: journal it in Mirsa's own
        // folder; Mirsa moves it into its defaults the next time it runs.
        store.update { $0.handleJournal = position }
    }

    // MARK: Edge gestures on the container's windows

    private func attachEdgeGestures() {
        for window in guestWindows where !(window.gestureRecognizers ?? []).contains(where: { $0 is MTEdgePanRecognizer }) {
            let pan = MTEdgePanRecognizer(target: self, action: #selector(edgePan(_:)))
            pan.delegate = self
            pan.maximumNumberOfTouches = 1
            pan.delaysTouchesBegan = false
            window.addGestureRecognizer(pan)
        }
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer is MTEdgePanRecognizer else { return true }
        // Our edge pans never begin while the switcher is open or the process is leaving.
        guard switcher == nil, let v = gestureRecognizer.view else { return false }
        let start = gestureRecognizer.location(in: v)
        return MTGestureClassifier.mayBegin(at: start.mt, in: v.bounds.size.mt)
    }

    @objc private func edgePan(_ pan: UIPanGestureRecognizer) {
        guard pan.state == .ended, let v = pan.view else { return }
        let t = pan.translation(in: v), velocity = pan.velocity(in: v)
        let end = pan.location(in: v)
        let start = CGPoint(x: end.x - t.x, y: end.y - t.y)
        let sample = MTGestureSample(start: start.mt, translation: t.mt, velocity: velocity.mt, bounds: v.bounds.size.mt)
        switch MTGestureClassifier.classify(sample, rtl: language.isRTL) {
        case .openSwitcher: send(.open)
        case .quickSwitch(let direction): send(.quickSwitch(direction))
        case .none: break
        }
    }

    // MARK: Snapshots and scene information (memory and Mirsa's own cache only)

    private func captureGuestImage(scale: CGFloat = 0.5) -> UIImage? {
        let windows = guestWindows.sorted { $0.windowLevel.rawValue < $1.windowLevel.rawValue }
        guard let first = windows.first else { return nil }
        let bounds = view.window?.bounds ?? first.bounds
        let format = UIGraphicsImageRendererFormat()
        format.scale = max(1, traitCollection.displayScale * scale)
        format.opaque = true
        return UIGraphicsImageRenderer(bounds: bounds, format: format).image { ctx in
            UIColor.black.setFill()
            ctx.fill(bounds)
            for w in windows { w.drawHierarchy(in: w.frame, afterScreenUpdates: false) }
        }
    }

    private func saveCurrentSnapshot() {
        store.writeSnapshot(captureGuestImage()?.jpegData(compressionQuality: 0.6), appID: context.appID)
    }

    private func captureSceneInfo() -> MTSceneInfo? {
        guard let scene = view.window?.windowScene else { return nil }
        let activity = scene.delegate?.stateRestorationActivity?(for: scene) ?? scene.userActivity
        var route: [String] = []
        var tab: Int?
        var vc = guestKeyWindow?.rootViewController
        var steps = 0
        while let current = vc, steps < 12 {
            steps += 1
            if let tabs = current as? UITabBarController {
                if tab == nil { tab = tabs.selectedIndex }
                vc = tabs.selectedViewController
                continue
            }
            if let nav = current as? UINavigationController {
                let top = nav.topViewController
                vc = (top === nav) ? nil : top
                continue
            }
            let label = current.navigationItem.title ?? current.title ?? String(describing: type(of: current))
            if !label.isEmpty { route.append(label) }
            vc = current.presentedViewController
        }
        let info = MTSceneInfo(activityType: activity?.activityType, activityTitle: activity?.title,
                               userInfoJSON: MTSceneInfo.userInfoJSON(activity?.userInfo), tabIndex: tab, route: route)
        return info.isEmpty ? nil : info
    }

    /// Best effort, without the container's data: the selected tab, and the guest's own
    /// NSUserActivity when its Info.plist declares that activity type.
    private func applyRestore(_ record: MTRestoreRecord) {
        guard let info = record.scene, let scene = view.window?.windowScene else { return }
        if let index = info.tabIndex, let tabs = guestKeyWindow?.rootViewController as? UITabBarController,
           index < (tabs.viewControllers?.count ?? 0) {
            tabs.selectedIndex = index
        }
        if let type = info.activityType, context.userActivityTypes.contains(type) {
            let activity = NSUserActivity(activityType: type)
            activity.title = info.activityTitle
            if let json = info.userInfoJSON, let data = json.data(using: .utf8),
               let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                activity.addUserInfoEntries(from: object)
            }
            if scene.delegate?.scene?(scene, continue: activity) == nil {
                _ = UIApplication.shared.delegate?.application?(UIApplication.shared, continue: activity, restorationHandler: { _ in })
            }
        }
    }

    // MARK: State machine

    private func send(_ event: MTEvent) {
        if event == .open {
            // Fresh cards and the running app's scene at the moment the switcher opens.
            let state = store.load()
            machine = MTSwitcher(recents: state.recents, currentAppID: context.appID, shelf: state.shelf)
            machine.updateScene(appID: context.appID, scene: captureSceneInfo())
        }
        let effects = machine.handle(event)
        for effect in effects { perform(effect) }
    }

    private func persistMachine() {
        let recents = machine.recents, shelf = machine.shelf
        store.update { state in
            state.recents = recents
            state.shelf = shelf
        }
    }

    private func perform(_ effect: MTEffect) {
        switch effect {
        case .present:
            saveCurrentSnapshot()
            persistMachine()
            presentSwitcher()
            // The owner is about to pick: preload the most likely targets (read-only).
            MTGuestFastSwitch.prewarmLikelyNext(machine.recents.ids.filter { $0 != context.appID }, context: context)
        case .dismiss:
            dismissSwitcher()
        case .askCloseAllConfirmation:
            askCloseAll()
        case .closeCard(let id, let returnsToHost):
            persistMachine()
            store.removeSnapshot(appID: id)
            if returnsToHost { leave() } else {
                switcher?.removeCard(id)
                switcher?.showRestoreOffer(machine.shelf.offer(now: Date()))
            }
        case .closeAll(let ids):
            persistMachine()
            ids.forEach { store.removeSnapshot(appID: $0) }
            leave()
        case .switchTo(let id):
            let tapAt = Date()
            saveCurrentSnapshot()
            let resume = machine.resumeRecord(for: id, now: Date())
            persistMachine()
            // Prewarm the target (read-only) before this process ends; fast host start next.
            let fast = MTGuestFastSwitch.prepareSwitch(to: id, context: context, tapAt: tapAt)
            store.update { state in
                state.pending = MTPendingLaunch(appID: id, requestedAt: Date(), restore: false)
                state.pendingRestore = resume
                state.fastSwitch = fast?.0
                if let warm = fast?.1 { state.warm = warm }
            }
            leave()
        case .returnToHost:
            saveCurrentSnapshot()
            persistMachine()
            leave()
        case .restore(let id):
            let tapAt = Date()
            var shelf = machine.shelf
            let record = shelf.take(id)
            let fast = MTGuestFastSwitch.prepareSwitch(to: id, context: context, tapAt: tapAt)
            store.update { state in
                state.recents = self.machine.recents
                state.shelf = shelf
                state.pendingRestore = record
                state.pending = MTPendingLaunch(appID: id, requestedAt: Date(), restore: true)
                state.fastSwitch = fast?.0
                if let warm = fast?.1 { state.warm = warm }
            }
            leave()
        }
    }

    // MARK: Switcher

    private func presentSwitcher() {
        let cards = MTLayout.cards(recents: machine.recents, current: context.appID) { [store] in store.snapshotURL(appID: $0) != nil }
        let view = MTSwitcherView(cards: cards, style: context.style, language: language,
                                  snapshot: { [weak self] id in
                                      guard let self else { return nil }
                                      return self.store.snapshotURL(appID: id).flatMap { UIImage(contentsOfFile: $0.path) }
                                  })
        view.onEvent = { [weak self] event in self?.send(event) }
        view.frame = self.view.bounds
        self.view.addSubview(view)
        switcher = view
        handle.isHidden = true
        view.showRestoreOffer(machine.shelf.offer(now: Date()))
        view.animateIn()
        setNeedsStatusBarAppearanceUpdate()
        UIAccessibility.post(notification: .screenChanged, argument: view)
        // The running app keeps running under the switcher: refresh its card live.
        liveTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let image = self.captureGuestImage(scale: 0.4) else { return }
                self.switcher?.updateLiveImage(image, appID: self.context.appID)
            }
        }
        if let image = captureGuestImage(scale: 0.4) { view.updateLiveImage(image, appID: context.appID) }
    }

    private func dismissSwitcher() {
        liveTimer?.invalidate()
        liveTimer = nil
        let old = switcher
        switcher = nil
        handle.isHidden = false
        old?.animateOut { old?.removeFromSuperview() }
        setNeedsStatusBarAppearanceUpdate()
        UIAccessibility.post(notification: .screenChanged, argument: nil)
    }

    private func askCloseAll() {
        let alert = UIAlertController(title: MTStrings.t(.closeAllTitle, language),
                                      message: MTStrings.t(.closeAllMessage, language), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: MTStrings.t(.cancel, language), style: .cancel) { [weak self] _ in
            MainActor.assumeIsolated { self?.send(.closeAllCancelled) }
        })
        alert.addAction(UIAlertAction(title: MTStrings.t(.closeAllConfirm, language), style: .destructive) { [weak self] _ in
            MainActor.assumeIsolated { self?.send(.closeAllConfirmed) }
        })
        alert.view.semanticContentAttribute = language.isRTL ? .forceRightToLeft : .forceLeftToRight
        present(alert, animated: true)
    }

    // MARK: Ending this process

    private func leave() {
        liveTimer?.invalidate()
        liveTimer = nil
        switcher?.showLeaving(MTStrings.t(.switching, language))
        MirsaGuestEndedDeliberately()
        let queued = context.hostBundleID.withCString { MirsaMultitaskRelaunchHost($0) } != 0
        // If LaunchServices refuses or never answers, say how to come back; the pending
        // switch stays valid for MTPendingLaunch.maxAge.
        DispatchQueue.main.asyncAfter(deadline: .now() + (queued ? 4 : 0.2)) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.switcher?.showLeaving(MTStrings.t(.returnFailed, self.language))
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { exit(0) }
            }
        }
    }
}

// MARK: - Handle view

@MainActor
final class MTHandleView: UIView {
    var onTap: (() -> Void)?
    var onDragEnded: ((CGPoint) -> Void)?
    private(set) var isDragging = false
    private var pill = UIVisualEffectView()
    private var dragOffset = CGPoint.zero

    func configure(style: MTThemeStyle, language: MTLanguage) {
        backgroundColor = .clear
        pill.removeFromSuperview()
        pill = MTGlass.makeView(style: style, clear: true, interactive: true)
        pill.isUserInteractionEnabled = false
        pill.clipsToBounds = true
        pill.layer.cornerCurve = .continuous
        pill.layer.borderWidth = 0.5
        pill.layer.borderColor = UIColor(mtHex: style.inkHex, alpha: 0.35).cgColor
        addSubview(pill)
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = MTStrings.t(.handleLabel, language)
        accessibilityHint = MTStrings.t(.handleHint, language)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(dragged(_:))))
    }

    func setPill(size: CGSize) {
        pill.frame = CGRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
        pill.layer.cornerRadius = min(size.width, size.height) / 2
    }

    override func accessibilityActivate() -> Bool { onTap?(); return true }

    @objc private func tapped() { onTap?() }

    @objc private func dragged(_ pan: UIPanGestureRecognizer) {
        guard let parent = superview else { return }
        let location = pan.location(in: parent)
        switch pan.state {
        case .began:
            isDragging = true
            dragOffset = CGPoint(x: center.x - location.x, y: center.y - location.y)
            UIView.animate(withDuration: 0.15) { self.transform = CGAffineTransform(scaleX: 1.15, y: 1.15) }
        case .changed:
            center = CGPoint(x: location.x + dragOffset.x, y: location.y + dragOffset.y)
        case .ended, .cancelled, .failed:
            isDragging = false
            UIView.animate(withDuration: 0.15) { self.transform = .identity }
            onDragEnded?(center)
        default: break
        }
    }
}

// MARK: - Switcher view

@MainActor
final class MTSwitcherView: UIView {
    var onEvent: ((MTEvent) -> Void)?
    private let style: MTThemeStyle
    private let language: MTLanguage
    private let backdrop: UIVisualEffectView
    private let dim = UIView()
    private let titleLabel = UILabel()
    private let scroll = UIScrollView()
    private let stack = UIStackView()
    private let emptyLabel = UILabel()
    private let bar: UIVisualEffectView
    private let buttons = UIStackView()
    private let restoreButton = UIButton(type: .system)
    private let leavingLabel = UILabel()
    private var cardViews: [String: MTCardView] = [:]
    private var restoreID: String?
    private var didScrollInitially = false

    init(cards: [MTCard], style: MTThemeStyle, language: MTLanguage, snapshot: @escaping (String) -> UIImage?) {
        self.style = style
        self.language = language
        backdrop = UIVisualEffectView(effect: UIAccessibility.isReduceTransparencyEnabled ? nil
            : UIBlurEffect(style: style.isLight ? .systemThinMaterialLight : .systemThinMaterialDark))
        bar = MTGlass.makeView(style: style, clear: false, interactive: true)
        super.init(frame: .zero)
        let direction: UISemanticContentAttribute = language.isRTL ? .forceRightToLeft : .forceLeftToRight
        semanticContentAttribute = direction
        let ink = UIColor(mtHex: style.inkHex)

        addSubview(backdrop)
        dim.backgroundColor = UIColor.black.withAlphaComponent(CGFloat(style.dimAlpha) * (UIAccessibility.isReduceTransparencyEnabled ? 1.6 : 1))
        addSubview(dim)
        dim.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(backgroundTapped)))

        titleLabel.text = MTStrings.t(.switcherTitle, language)
        titleLabel.font = .preferredFont(forTextStyle: .headline)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = ink
        titleLabel.textAlignment = .natural
        titleLabel.accessibilityTraits = .header
        addSubview(titleLabel)

        scroll.showsHorizontalScrollIndicator = false
        scroll.alwaysBounceHorizontal = true
        scroll.clipsToBounds = false
        scroll.semanticContentAttribute = direction
        addSubview(scroll)
        stack.axis = .horizontal
        stack.spacing = 18
        stack.alignment = .center
        stack.semanticContentAttribute = direction
        scroll.addSubview(stack)

        for card in cards {
            let v = MTCardView(card: card, style: style, language: language, image: snapshot(card.appID))
            v.onTap = { [weak self] id in self?.onEvent?(.tapCard(id)) }
            v.onClose = { [weak self] id in self?.onEvent?(.swipeUpCard(id)) }
            cardViews[card.appID] = v
            stack.addArrangedSubview(v)
        }
        emptyLabel.text = MTStrings.t(.noApps, language)
        emptyLabel.textColor = UIColor(mtHex: style.secondaryInkHex)
        emptyLabel.font = .preferredFont(forTextStyle: .subheadline)
        emptyLabel.textAlignment = .center
        emptyLabel.isHidden = cards.count > 1
        addSubview(emptyLabel)

        restoreButton.isHidden = true
        restoreButton.titleLabel?.font = .preferredFont(forTextStyle: .subheadline)
        restoreButton.titleLabel?.adjustsFontForContentSizeCategory = true
        restoreButton.titleLabel?.numberOfLines = 2
        restoreButton.tintColor = UIColor(mtHex: style.accentHex)
        restoreButton.backgroundColor = UIColor(mtHex: style.glassTintHex, alpha: 0.25)
        restoreButton.layer.cornerRadius = 18
        restoreButton.layer.cornerCurve = .continuous
        restoreButton.contentEdgeInsets = UIEdgeInsets(top: 8, left: 16, bottom: 8, right: 16)
        restoreButton.addTarget(self, action: #selector(restoreTapped), for: .touchUpInside)
        addSubview(restoreButton)

        bar.clipsToBounds = true
        bar.layer.cornerCurve = .continuous
        addSubview(bar)
        buttons.axis = .horizontal
        buttons.distribution = .fillEqually
        buttons.spacing = 6
        buttons.semanticContentAttribute = direction
        bar.contentView.addSubview(buttons)
        for event in MTLayout.buttonOrder {
            buttons.addArrangedSubview(makeButton(for: event, ink: ink, enabled: event != .closeAllTapped || !cards.isEmpty))
        }

        leavingLabel.isHidden = true
        leavingLabel.textColor = ink
        leavingLabel.font = .preferredFont(forTextStyle: .title3)
        leavingLabel.textAlignment = .center
        leavingLabel.numberOfLines = 0
        addSubview(leavingLabel)

        accessibilityViewIsModal = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func makeButton(for event: MTEvent, ink: UIColor, enabled: Bool) -> UIButton {
        let (key, symbol): (MTStringKey, String) = {
            switch event {
            case .minimizeAll: return (.minimizeAll, "rectangle.stack")
            case .closeAllTapped: return (.closeAll, "xmark.circle")
            default: return (.backToMirsa, "house")
            }
        }()
        var config = UIButton.Configuration.plain()
        config.image = UIImage(systemName: symbol)
        config.imagePlacement = .top
        config.imagePadding = 4
        config.title = MTStrings.t(key, language)
        config.baseForegroundColor = event == .closeAllTapped ? UIColor.systemRed : ink
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attrs in
            var a = attrs
            a.font = UIFont.preferredFont(forTextStyle: .caption1)
            return a
        }
        let button = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in
            self?.onEvent?(event)
        })
        button.isEnabled = enabled
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        return button
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        backdrop.frame = bounds
        dim.frame = bounds
        let safe = safeAreaInsets
        let side: CGFloat = 20
        titleLabel.frame = CGRect(x: side, y: safe.top + 12, width: bounds.width - side * 2, height: 28)

        let barHeight: CGFloat = 70
        bar.frame = CGRect(x: side, y: bounds.height - safe.bottom - barHeight - 10, width: bounds.width - side * 2, height: barHeight)
        bar.layer.cornerRadius = 26
        buttons.frame = bar.contentView.bounds.insetBy(dx: 8, dy: 6)

        let restoreSize = restoreButton.sizeThatFits(CGSize(width: bounds.width - side * 2, height: 60))
        restoreButton.frame = CGRect(x: (bounds.width - restoreSize.width) / 2, y: bar.frame.minY - restoreSize.height - 12,
                                     width: restoreSize.width, height: restoreSize.height)

        let top = titleLabel.frame.maxY + 16
        let bottom = (restoreButton.isHidden ? bar.frame.minY : restoreButton.frame.minY) - 16
        let cardHeight = max(120, bottom - top - 40)
        let aspect = bounds.width / max(bounds.height, 1)
        let cardWidth = min(bounds.width * 0.66, cardHeight * aspect)
        scroll.frame = CGRect(x: 0, y: top, width: bounds.width, height: bottom - top)
        for v in cardViews.values { v.size = CGSize(width: cardWidth, height: cardHeight) }
        let inset = max(side, (bounds.width - cardWidth) / 2)
        let count = CGFloat(cardViews.count)
        let contentWidth = count * cardWidth + max(0, count - 1) * stack.spacing
        stack.frame = CGRect(x: inset, y: 0, width: contentWidth, height: scroll.bounds.height)
        scroll.contentSize = CGSize(width: contentWidth + inset * 2, height: scroll.bounds.height)
        if !didScrollInitially, bounds.width > 0 {
            didScrollInitially = true
            let maxX = max(0, scroll.contentSize.width - scroll.bounds.width)
            scroll.contentOffset = CGPoint(x: maxX * CGFloat(MTLayout.initialScrollFraction(rtl: language.isRTL)), y: 0)
        }
        emptyLabel.frame = CGRect(x: side, y: scroll.frame.maxY - 30, width: bounds.width - side * 2, height: 24)
        leavingLabel.frame = bounds.insetBy(dx: 32, dy: bounds.height * 0.35)
    }

    func updateLiveImage(_ image: UIImage, appID: String) { cardViews[appID]?.setImage(image) }

    func removeCard(_ id: String) {
        guard let v = cardViews.removeValue(forKey: id) else { return }
        UIView.animate(withDuration: 0.25, animations: { v.isHidden = true; self.stack.layoutIfNeeded() }) { _ in
            v.removeFromSuperview()
            self.emptyLabel.isHidden = self.cardViews.count > 1
            self.setNeedsLayout()
        }
    }

    func showRestoreOffer(_ record: MTRestoreRecord?) {
        restoreID = record?.appID
        guard let record, record.reason != .resume else { restoreButton.isHidden = true; setNeedsLayout(); return }
        restoreButton.setTitle(MTStrings.f(.restoreOffer, language, record.name) + " · " + MTStrings.t(.restore, language), for: .normal)
        restoreButton.isHidden = false
        setNeedsLayout()
    }

    func showLeaving(_ text: String) {
        isUserInteractionEnabled = false
        scroll.isHidden = true
        bar.isHidden = true
        restoreButton.isHidden = true
        emptyLabel.isHidden = true
        leavingLabel.text = text
        leavingLabel.isHidden = false
        UIAccessibility.post(notification: .announcement, argument: text)
    }

    func animateIn() {
        alpha = 0
        scroll.transform = CGAffineTransform(scaleX: 1.08, y: 1.08)
        UIView.animate(withDuration: 0.32, delay: 0, usingSpringWithDamping: 0.86, initialSpringVelocity: 0.3) {
            self.alpha = 1
            self.scroll.transform = .identity
        }
    }

    func animateOut(_ done: @escaping () -> Void) {
        UIView.animate(withDuration: 0.22, animations: { self.alpha = 0 }) { _ in done() }
    }

    @objc private func backgroundTapped() { onEvent?(.dismiss) }
    @objc private func restoreTapped() { if let id = restoreID { onEvent?(.restore(id)) } }

    override func accessibilityPerformEscape() -> Bool { onEvent?(.dismiss); return true }
}

// MARK: - Card

@MainActor
final class MTCardView: UIView {
    var onTap: ((String) -> Void)?
    var onClose: ((String) -> Void)?
    var size: CGSize = .zero { didSet { invalidateIntrinsicContentSize(); setNeedsLayout() } }
    private let appID: String
    private let imageView = UIImageView()
    private let nameLabel = UILabel()
    private let badge = UILabel()

    init(card: MTCard, style: MTThemeStyle, language: MTLanguage, image: UIImage?) {
        appID = card.appID
        super.init(frame: .zero)
        semanticContentAttribute = language.isRTL ? .forceRightToLeft : .forceLeftToRight
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.layer.cornerRadius = 22
        imageView.layer.cornerCurve = .continuous
        imageView.backgroundColor = UIColor(mtHex: style.glassTintHex, alpha: 0.35)
        imageView.image = image
        imageView.layer.borderWidth = card.isLive ? 1.5 : 0.5
        imageView.layer.borderColor = (card.isLive ? UIColor(mtHex: style.accentHex) : UIColor(mtHex: style.inkHex, alpha: 0.2)).cgColor
        addSubview(imageView)

        nameLabel.text = card.name
        nameLabel.textColor = UIColor(mtHex: style.inkHex)
        nameLabel.font = .preferredFont(forTextStyle: .subheadline)
        nameLabel.adjustsFontForContentSizeCategory = true
        nameLabel.textAlignment = .natural
        addSubview(nameLabel)

        badge.text = MTStrings.t(card.isLive ? .live : .suspended, language)
        badge.textColor = card.isLive ? UIColor(mtHex: style.accentHex) : UIColor(mtHex: style.secondaryInkHex)
        badge.font = .preferredFont(forTextStyle: .caption2)
        badge.adjustsFontForContentSizeCategory = true
        badge.textAlignment = .natural
        addSubview(badge)

        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = card.name + ", " + badge.text!
        accessibilityHint = MTStrings.t(.closeAppHint, language)
        accessibilityCustomActions = [UIAccessibilityCustomAction(name: MTStrings.t(.closeAppHint, language)) { [weak self] _ in
            guard let self else { return false }
            self.onClose?(self.appID)
            return true
        }]
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
        addGestureRecognizer(pan)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var intrinsicContentSize: CGSize { size }

    override func layoutSubviews() {
        super.layoutSubviews()
        let labelHeight: CGFloat = 40
        imageView.frame = CGRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - labelHeight))
        let rtl = semanticContentAttribute == .forceRightToLeft
        nameLabel.textAlignment = rtl ? .right : .left
        badge.textAlignment = rtl ? .right : .left
        nameLabel.frame = CGRect(x: 4, y: imageView.frame.maxY + 4, width: bounds.width - 8, height: 20)
        badge.frame = CGRect(x: 4, y: nameLabel.frame.maxY, width: bounds.width - 8, height: 16)
    }

    func setImage(_ image: UIImage) { imageView.image = image }

    @objc private func tapped() { onTap?(appID) }

    @objc private func panned(_ pan: UIPanGestureRecognizer) {
        let t = pan.translation(in: self)
        switch pan.state {
        case .changed:
            let up = min(0, t.y)
            transform = CGAffineTransform(translationX: 0, y: up)
            alpha = 1 - min(0.6, abs(up) / 400)
        case .ended, .cancelled:
            let velocity = pan.velocity(in: self).y
            if pan.state == .ended && (t.y < -140 || velocity < -900) {
                UIView.animate(withDuration: 0.22, animations: {
                    self.transform = CGAffineTransform(translationX: 0, y: -(self.window?.bounds.height ?? 900))
                    self.alpha = 0
                }) { _ in self.onClose?(self.appID) }
            } else {
                UIView.animate(withDuration: 0.3, delay: 0, usingSpringWithDamping: 0.8, initialSpringVelocity: 0.4) {
                    self.transform = .identity
                    self.alpha = 1
                }
            }
        default: break
        }
    }
}

// MARK: - Restore banner in Mirsa (after an accidental close of the running app)

@MainActor
enum MTRestoreBanner {
    private static var window: MTPassthroughWindow?

    static func show(record: MTRestoreRecord, language: MTLanguage, style: MTThemeStyle) {
        guard window == nil,
              let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive }) else { return }
        let w = MTPassthroughWindow(windowScene: scene)
        w.windowLevel = UIWindow.Level(rawValue: UIWindow.Level.alert.rawValue + 10)
        w.backgroundColor = .clear
        let host = UIViewController()
        host.view.backgroundColor = .clear
        w.rootViewController = host

        let pill = MTGlass.makeView(style: style, clear: false, interactive: true)
        pill.clipsToBounds = true
        pill.layer.cornerRadius = 24
        pill.layer.cornerCurve = .continuous
        var config = UIButton.Configuration.plain()
        config.title = MTStrings.f(.restoreOffer, language, record.name) + " · " + MTStrings.t(.restore, language)
        config.image = UIImage(systemName: "arrow.uturn.backward.circle")
        config.imagePadding = 8
        config.baseForegroundColor = UIColor(mtHex: style.inkHex)
        let button = UIButton(configuration: config, primaryAction: UIAction { _ in
            MainActor.assumeIsolated {
                dismiss()
                MirsaMultitaskHostBridge.restore(record.appID)
            }
        })
        button.semanticContentAttribute = language.isRTL ? .forceRightToLeft : .forceLeftToRight
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        pill.contentView.addSubview(button)
        host.view.addSubview(pill)
        let fit = button.sizeThatFits(CGSize(width: scene.coordinateSpace.bounds.width - 40, height: 60))
        let width = min(scene.coordinateSpace.bounds.width - 40, fit.width + 24)
        pill.frame = CGRect(x: (scene.coordinateSpace.bounds.width - width) / 2, y: 60, width: width, height: 48)
        button.frame = pill.contentView.bounds
        button.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        w.isHidden = false
        window = w
        UIAccessibility.post(notification: .announcement, argument: config.title)
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { MainActor.assumeIsolated { dismiss() } }
    }

    static func dismiss() {
        window?.isHidden = true
        window = nil
    }
}
