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
    private var bubblePosition: MTHandlePosition
    private let bubble = MTFloatingBubbleView()
    private let topPill = MTTopPillView()
    private var panStarts: [ObjectIdentifier: Date] = [:]
    private var holdFired: Set<ObjectIdentifier> = []
    private var isLeaving = false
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
        bubblePosition = context.bubble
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
        handle.onTap = { [weak self] in self?.openFromTrigger() }
        handle.onDragEnded = { [weak self] center in self?.handleDropped(at: center) }
        handle.isHidden = !context.openMethods.contains(.glassHandle)
        view.addSubview(handle)

        bubble.configure(style: context.style, language: language, appID: context.appID)
        bubble.onTap = { [weak self] in self?.openFromTrigger() }
        bubble.onDragEnded = { [weak self] center in self?.bubbleDropped(at: center) }
        bubble.isHidden = !context.openMethods.contains(.floatingBubble)
        view.addSubview(bubble)

        topPill.configure(style: context.style, language: language)
        topPill.onTap = { [weak self] in self?.openFromTrigger() }
        topPill.isHidden = !context.openMethods.contains(.topStatusPill)
        view.addSubview(topPill)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if !handle.isDragging { placeHandle(animated: false) }
        if !bubble.isDragging { placeBubble(animated: false) }
        placeTopPill()
        switcher?.frame = view.bounds
    }

    func didInstall() {
        attachEdgeGestures()
        keyObserver = NotificationCenter.default.addObserver(forName: UIWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.attachEdgeGestures() }
        }
        setNeedsUpdateOfScreenEdgesDeferringSystemGestures()
        if let record = MirsaMultitaskGuest.pendingRestore {
            MirsaMultitaskGuest.pendingRestore = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                MainActor.assumeIsolated { self?.applyRestore(record) }
            }
        }
    }

    // MARK: Handle, bubble and top pill

    /// Every visible open trigger (handle, bubble, top pill, swipe-and-hold) gives the
    /// same light haptic before the switcher comes up.
    private func openFromTrigger() {
        let generator = UIImpactFeedbackGenerator(style: .light)
        generator.impactOccurred()
        send(.open)
    }

    private func placeBubble(animated: Bool) {
        let d = CGFloat(MTBubbleLayout.diameter)
        let c = MTBubbleLayout.center(for: bubblePosition, in: view.bounds.size.mt, safe: view.safeAreaInsets.mt)
        let apply = {
            self.bubble.bounds = CGRect(x: 0, y: 0, width: d, height: d)
            self.bubble.center = CGPoint(x: c.x, y: c.y)
        }
        if animated {
            UIView.animate(withDuration: 0.32, delay: 0, usingSpringWithDamping: 0.8, initialSpringVelocity: 0.4, options: [.allowUserInteraction], animations: apply)
        } else { apply() }
    }

    private func bubbleDropped(at center: CGPoint) {
        bubblePosition = MTBubbleLayout.snap(center: center.mt, in: view.bounds.size.mt, safe: view.safeAreaInsets.mt)
        placeBubble(animated: true)
        let position = bubblePosition
        // Inside a container, defaults belong to the guest: journal it in Mirsa's own
        // folder; Mirsa moves it into its defaults the next time it runs.
        store.update { $0.bubbleJournal = position }
    }

    private func placeTopPill() {
        let safe = view.safeAreaInsets
        let w: CGFloat = 46, h: CGFloat = 28
        // Beside the Dynamic Island when there is a deep top safe area, else at the top edge.
        let island = safe.top > 40
        let y: CGFloat = island ? max(6, safe.top - 36) : safe.top + 4
        let offset: CGFloat = island ? 62 + w / 2 + 6 : 0
        let midX = view.bounds.midX + (language.isRTL ? -offset : offset)
        topPill.bounds = CGRect(x: 0, y: 0, width: w, height: h)
        topPill.center = CGPoint(x: min(max(midX, safe.left + w / 2 + 4), view.bounds.width - safe.right - w / 2 - 4), y: y + h / 2)
    }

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
        let allowed = MTGestureClassifier.mayBegin(at: start.mt, in: v.bounds.size.mt)
        if allowed {
            panStarts[ObjectIdentifier(gestureRecognizer)] = Date()
            holdFired.remove(ObjectIdentifier(gestureRecognizer))
        }
        return allowed
    }

    @objc private func edgePan(_ pan: UIPanGestureRecognizer) {
        guard let v = pan.view else { return }
        let key = ObjectIdentifier(pan)
        let t = pan.translation(in: v), velocity = pan.velocity(in: v)
        let end = pan.location(in: v)
        let start = CGPoint(x: end.x - t.x, y: end.y - t.y)
        let sample = MTGestureSample(start: start.mt, translation: t.mt, velocity: velocity.mt, bounds: v.bounds.size.mt)
        let holdEnabled = context.openMethods.contains(.bottomHold)
        if pan.state == .changed {
            // Swipe up from the bottom edge and rest the finger in the middle: opens the
            // switcher while the finger is still down. A quick swipe never reaches here
            // long enough and is left to the system, so it keeps going Home.
            guard holdEnabled, switcher == nil, !holdFired.contains(key) else { return }
            let elapsed = Date().timeIntervalSince(panStarts[key] ?? Date())
            if MTBottomSwipeClassifier.heldLongEnough(translation: t.mt, velocity: velocity.mt, elapsed: elapsed, bounds: v.bounds.size.mt) {
                _ = holdFired.insert(key)
                openFromTrigger()
            }
            return
        }
        guard pan.state == .ended else {
            if pan.state == .cancelled || pan.state == .failed { holdFired.remove(key) }
            return
        }
        holdFired.remove(key)
        panStarts[key] = nil
        switch MTBottomSwipeClassifier.classify(sample, rtl: language.isRTL, holdEnabled: holdEnabled) {
        case .openSwitcher: openFromTrigger()
        case .quickSwitch(let direction): send(.quickSwitch(direction))
        case .holdOpen, .ignore: break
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
            saveCurrentSnapshot()
            let resume = machine.resumeRecord(for: id, now: Date())
            persistMachine()
            store.update { state in
                state.pending = MTPendingLaunch(appID: id, requestedAt: Date(), restore: false)
                state.pendingRestore = resume
            }
            leave()
        case .returnToHost:
            saveCurrentSnapshot()
            persistMachine()
            leave()
        case .restore(let id):
            var shelf = machine.shelf
            let record = shelf.take(id)
            store.update { state in
                state.recents = self.machine.recents
                state.shelf = shelf
                state.pendingRestore = record
                state.pending = MTPendingLaunch(appID: id, requestedAt: Date(), restore: true)
            }
            leave()
        }
    }

    // MARK: Switcher

    private func presentSwitcher() {
        let cards = MTLayout.cards(recents: machine.recents, current: context.appID) { [store] in store.snapshotURL(appID: $0) != nil }
        let view = MTSwitcherView(cards: cards, style: context.style, language: language,
                                  switcherStyle: context.switcherStyle,
                                  snapshot: { [weak self] id in
                                      guard let self else { return nil }
                                      return self.store.snapshotURL(appID: id).flatMap { UIImage(contentsOfFile: $0.path) }
                                  })
        view.onEvent = { [weak self] event in self?.send(event) }
        view.frame = self.view.bounds
        self.view.addSubview(view)
        switcher = view
        handle.isHidden = true
        bubble.isHidden = true
        topPill.isHidden = true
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
        handle.isHidden = !context.openMethods.contains(.glassHandle)
        bubble.isHidden = !context.openMethods.contains(.floatingBubble)
        topPill.isHidden = !context.openMethods.contains(.topStatusPill)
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
        guard !isLeaving else { return }
        isLeaving = true
        liveTimer?.invalidate()
        liveTimer = nil
        switcher?.showLeaving(MTStrings.t(.switching, language))

        // Graceful guest flush: the guest gets the normal in-process lifecycle it would
        // see when an app goes to the background and terminates, so it can save its own
        // state before this process ends. Standard notifications only: no new App ID,
        // no entitlement changes, container data is never touched.
        var plan = MTGuestFlushPlan()
        let steps = plan.begin()
        for step in steps where step != .willTerminate && step != .synchronizeDefaults {
            postGuestLifecycle(step)
        }

        // Short settle delay so synchronous / main-queue observers of the background
        // notifications run before the host relaunch or exit.
        DispatchQueue.main.asyncAfter(deadline: .now() + MTGuestFlushPlan.settleDelay) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                for step in steps where step == .willTerminate || step == .synchronizeDefaults {
                    self.postGuestLifecycle(step)
                }
                MirsaGuestEndedDeliberately()
                let queued = self.context.hostBundleID.withCString { MirsaMultitaskRelaunchHost($0) } != 0
                // If LaunchServices refuses or never answers, say how to come back; the pending
                // switch stays valid for MTPendingLaunch.maxAge.
                DispatchQueue.main.asyncAfter(deadline: .now() + (queued ? MTGuestFlushPlan.relaunchDelay : 0.2)) { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.switcher?.showLeaving(MTStrings.t(.returnFailed, self.language))
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { exit(0) }
                    }
                }
            }
        }
    }

    /// Active scenes the guest app can see right now (its own window scene included).
    private func activeWindowScenes() -> [UIWindowScene] {
        var scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive }
        if let own = view.window?.windowScene, !scenes.contains(where: { $0 === own }) {
            scenes.append(own)
        }
        return scenes
    }

    /// One step of the graceful guest flush (see MTGuestFlushPlan).
    private func postGuestLifecycle(_ step: MTGuestFlushStep) {
        let center = NotificationCenter.default
        let app = UIApplication.shared
        switch step {
        case .willResignActive:
            center.post(name: UIApplication.willResignActiveNotification, object: app)
        case .scenesWillDeactivate:
            activeWindowScenes().forEach { center.post(name: UIScene.willDeactivateNotification, object: $0) }
        case .didEnterBackground:
            center.post(name: UIApplication.didEnterBackgroundNotification, object: app)
        case .scenesDidEnterBackground:
            activeWindowScenes().forEach { center.post(name: UIScene.didEnterBackgroundNotification, object: $0) }
        case .willTerminate:
            center.post(name: UIApplication.willTerminateNotification, object: app)
        case .synchronizeDefaults:
            UserDefaults.standard.synchronize()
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

// MARK: - Deck palette (Spatial Liquid Glass + Cover Flow)

private enum MTDeckPalette {
    static let liveGreen = UIColor(mtHex: 0x34D399)
    static let coral = UIColor(mtHex: 0xFF6B6B)
    static let coverInk = UIColor(mtHex: 0xF5F5F7)
    static let coverSecondary = UIColor(mtHex: 0x9AA0A8)
    /// Fixed dark tokens for the Cover Flow deck (studio obsidian, white ink).
    static let coverStyle = MTThemeStyle(themeRaw: "coverFlow", isLight: false, accentHex: 0xFF6B6B,
                                         inkHex: 0xF5F5F7, secondaryInkHex: 0x9AA0A8,
                                         glassTintHex: 0x1B1E24, glassTintAlpha: 0.35,
                                         usesNativeGlass: true, dimAlpha: 0.6)
}

// MARK: - Floating glass bubble (AssistiveTouch-style open method)

@MainActor
final class MTFloatingBubbleView: UIView {
    var onTap: (() -> Void)?
    var onDragEnded: ((CGPoint) -> Void)?
    private(set) var isDragging = false
    private let glass = UIVisualEffectView()
    private let iconView = UIImageView()
    private var dragOffset = CGPoint.zero
    private var configured = false
    private let idleAlpha: CGFloat = 0.86

    func configure(style: MTThemeStyle, language: MTLanguage, appID: String) {
        backgroundColor = .clear
        glass.removeFromSuperview()
        glass.effect = UIAccessibility.isReduceTransparencyEnabled ? nil
            : UIBlurEffect(style: style.isLight ? .systemUltraThinMaterialLight : .systemUltraThinMaterialDark)
        glass.contentView.backgroundColor = UIColor(mtHex: style.isLight ? 0xFFFFFF : 0x111318,
                                                    alpha: UIAccessibility.isReduceTransparencyEnabled ? 0.94 : 0.35)
        glass.clipsToBounds = true
        glass.layer.cornerCurve = .continuous
        glass.layer.borderWidth = 1
        glass.layer.borderColor = UIColor(mtHex: style.isLight ? 0x000000 : 0xFFFFFF,
                                         alpha: style.isLight ? 0.14 : 0.30).cgColor
        glass.isUserInteractionEnabled = false
        addSubview(glass)
        iconView.contentMode = .scaleAspectFill
        iconView.clipsToBounds = true
        iconView.layer.cornerCurve = .continuous
        iconView.image = MirsaIconCache.image(id: appID, path: AppsStore.iconURL(appID).path)
            ?? UIImage(systemName: "app.fill")
        iconView.tintColor = UIColor(mtHex: style.secondaryInkHex)
        iconView.backgroundColor = UIColor(mtHex: style.isLight ? 0xF2F4F8 : 0x1A1D22, alpha: 0.9)
        glass.contentView.addSubview(iconView)
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = style.isLight ? 0.18 : 0.40
        layer.shadowRadius = 14
        layer.shadowOffset = CGSize(width: 0, height: 6)
        alpha = idleAlpha
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = MTStrings.t(.bubbleLabel, language)
        accessibilityHint = MTStrings.t(.bubbleHint, language)
        if !configured {
            configured = true
            addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
            addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(dragged(_:))))
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        glass.frame = bounds
        glass.layer.cornerRadius = min(bounds.width, bounds.height) / 2
        iconView.frame = bounds.insetBy(dx: 10, dy: 10)
        iconView.layer.cornerRadius = min(iconView.bounds.width, iconView.bounds.height) * 0.28
        layer.shadowPath = UIBezierPath(ovalIn: bounds).cgPath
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
            UIView.animate(withDuration: 0.15) {
                self.alpha = 1
                self.transform = CGAffineTransform(scaleX: 1.08, y: 1.08)
            }
        case .changed:
            center = CGPoint(x: location.x + dragOffset.x, y: location.y + dragOffset.y)
        case .ended, .cancelled, .failed:
            isDragging = false
            UIView.animate(withDuration: 0.2) {
                self.alpha = self.idleAlpha
                self.transform = .identity
            }
            onDragEnded?(center)
        default: break
        }
    }
}

// MARK: - Top status pill (beside the Dynamic Island)

@MainActor
final class MTTopPillView: UIView {
    var onTap: (() -> Void)?
    private let glass = UIVisualEffectView()
    private let glyph = UIImageView()
    private var configured = false

    func configure(style: MTThemeStyle, language: MTLanguage) {
        backgroundColor = .clear
        glass.removeFromSuperview()
        glass.effect = UIAccessibility.isReduceTransparencyEnabled ? nil
            : UIBlurEffect(style: style.isLight ? .systemUltraThinMaterialLight : .systemUltraThinMaterialDark)
        glass.contentView.backgroundColor = UIColor(mtHex: style.isLight ? 0xFFFFFF : 0x111318,
                                                    alpha: UIAccessibility.isReduceTransparencyEnabled ? 0.94 : 0.32)
        glass.clipsToBounds = true
        glass.layer.cornerCurve = .continuous
        glass.layer.borderWidth = 1
        glass.layer.borderColor = UIColor(mtHex: style.isLight ? 0x000000 : 0xFFFFFF,
                                         alpha: style.isLight ? 0.14 : 0.30).cgColor
        glass.isUserInteractionEnabled = false
        addSubview(glass)
        glyph.image = UIImage(systemName: "square.stack.3d.up.fill")
        glyph.tintColor = UIColor(mtHex: style.inkHex)
        glyph.contentMode = .scaleAspectFit
        glyph.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        glass.contentView.addSubview(glyph)
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = style.isLight ? 0.16 : 0.35
        layer.shadowRadius = 10
        layer.shadowOffset = CGSize(width: 0, height: 4)
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = MTStrings.t(.topPillLabel, language)
        accessibilityHint = MTStrings.t(.topPillHint, language)
        if !configured {
            configured = true
            addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        glass.frame = bounds
        glass.layer.cornerRadius = bounds.height / 2
        glyph.frame = bounds.insetBy(dx: 9, dy: 7)
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: bounds.height / 2).cgPath
    }

    override func accessibilityActivate() -> Bool { onTap?(); return true }

    @objc private func tapped() { onTap?() }
}

// MARK: - Switcher view (classic strip, Spatial Liquid Glass deck, Cover Flow deck)

@MainActor
final class MTSwitcherView: UIView, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    var onEvent: ((MTEvent) -> Void)?
    private let style: MTThemeStyle
    private let effectiveStyle: MTThemeStyle
    private let switcherStyle: MTSwitcherStyle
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
    private let restoreGlass: UIVisualEffectView
    private let leavingLabel = UILabel()
    private let deckBackdrop = UIVisualEffectView()
    private let deckGradient = CAGradientLayer()
    private let deckDim = UIView()
    private let countBadge = UILabel()
    private var cardViews: [String: MTCardView] = [:]
    private var deckIDs: [String] = []
    private var deckFocusLogical = 0
    private var deckStep: CGFloat = 1
    private var isLayingOutDeck = false
    private var didPlaceDeck = false
    private var restoreID: String?
    private var didScrollInitially = false

    init(cards: [MTCard], style: MTThemeStyle, language: MTLanguage,
         switcherStyle: MTSwitcherStyle = .classic, snapshot: @escaping (String) -> UIImage?) {
        self.style = style
        self.switcherStyle = switcherStyle
        self.language = language
        let chromeStyle = switcherStyle == .coverFlow ? MTDeckPalette.coverStyle : style
        effectiveStyle = chromeStyle
        backdrop = UIVisualEffectView(effect: UIAccessibility.isReduceTransparencyEnabled ? nil
            : UIBlurEffect(style: style.isLight ? .systemThinMaterialLight : .systemThinMaterialDark))
        bar = MTGlass.makeView(style: chromeStyle, clear: false, interactive: true)
        restoreGlass = MTGlass.makeView(style: chromeStyle, clear: false, interactive: false)
        super.init(frame: .zero)
        let isDeck = switcherStyle.isDeck
        let direction: UISemanticContentAttribute = language.isRTL ? .forceRightToLeft : .forceLeftToRight
        semanticContentAttribute = direction
        let ink = UIColor(mtHex: effectiveStyle.inkHex)
        let accent = switcherStyle == .coverFlow ? MTDeckPalette.coverInk : UIColor(mtHex: style.accentHex)

        if isDeck {
            deckBackdrop.effect = UIAccessibility.isReduceTransparencyEnabled ? nil
                : UIBlurEffect(style: switcherStyle == .coverFlow ? .systemUltraThinMaterialDark
                                                                : (style.isLight ? .systemUltraThinMaterialLight : .systemUltraThinMaterialDark))
            deckBackdrop.clipsToBounds = true
            addSubview(deckBackdrop)
            deckGradient.startPoint = CGPoint(x: 0.5, y: 0)
            deckGradient.endPoint = CGPoint(x: 0.5, y: 1)
            deckBackdrop.contentView.layer.addSublayer(deckGradient)
            addSubview(deckDim)
            deckDim.backgroundColor = .clear
            deckDim.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(backgroundTapped)))
            backdrop.isHidden = true
            dim.isHidden = true
        } else {
            addSubview(backdrop)
            dim.backgroundColor = UIColor.black.withAlphaComponent(CGFloat(style.dimAlpha) * (UIAccessibility.isReduceTransparencyEnabled ? 1.6 : 1))
            addSubview(dim)
            dim.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(backgroundTapped)))
        }

        titleLabel.text = MTStrings.t(.switcherTitle, language)
        titleLabel.font = .preferredFont(forTextStyle: .headline)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = ink
        titleLabel.textAlignment = .natural
        titleLabel.accessibilityTraits = .header
        addSubview(titleLabel)

        scroll.showsHorizontalScrollIndicator = false
        scroll.alwaysBounceHorizontal = true
        scroll.clipsToBounds = isDeck
        scroll.semanticContentAttribute = direction
        scroll.decelerationRate = isDeck ? .fast : .normal
        if isDeck { scroll.contentInsetAdjustmentBehavior = .never }
        addSubview(scroll)
        stack.axis = .horizontal
        stack.spacing = 18
        stack.alignment = .center
        stack.semanticContentAttribute = direction
        if !isDeck { scroll.addSubview(stack) }

        let presentation: MTCardPresentation = switcherStyle == .spatialGlass ? .spatialCapsule
            : (switcherStyle == .coverFlow ? .coverFlow : .classic)
        let cardStyle = switcherStyle == .coverFlow ? MTDeckPalette.coverStyle : style
        for card in cards {
            let icon: UIImage? = presentation == .spatialCapsule
                ? MirsaIconCache.image(id: card.appID, path: AppsStore.iconURL(card.appID).path)
                : nil
            let v = MTCardView(card: card, style: cardStyle, language: language, image: snapshot(card.appID),
                               presentation: presentation, icon: icon)
            v.onTap = { [weak self] id in self?.onEvent?(.tapCard(id)) }
            v.onClose = { [weak self] id in self?.onEvent?(.swipeUpCard(id)) }
            cardViews[card.appID] = v
            if isDeck {
                deckIDs.append(card.appID)
                scroll.addSubview(v)
            } else {
                stack.addArrangedSubview(v)
            }
        }
        emptyLabel.text = MTStrings.t(.noApps, language)
        emptyLabel.textColor = UIColor(mtHex: effectiveStyle.secondaryInkHex)
        emptyLabel.font = .preferredFont(forTextStyle: .subheadline)
        emptyLabel.textAlignment = .center
        emptyLabel.isHidden = cards.count > 1
        addSubview(emptyLabel)

        restoreButton.isHidden = true
        restoreButton.titleLabel?.font = .preferredFont(forTextStyle: .subheadline)
        restoreButton.titleLabel?.adjustsFontForContentSizeCategory = true
        restoreButton.titleLabel?.numberOfLines = 2
        restoreButton.tintColor = accent
        if isDeck {
            restoreButton.backgroundColor = .clear
            restoreButton.layer.cornerRadius = 22
            restoreButton.layer.cornerCurve = .continuous
            restoreButton.contentEdgeInsets = UIEdgeInsets(top: 8, left: 18, bottom: 8, right: 18)
            restoreGlass.clipsToBounds = true
            restoreGlass.layer.cornerRadius = 22
            restoreGlass.layer.cornerCurve = .continuous
            restoreGlass.isHidden = true
            restoreGlass.isUserInteractionEnabled = false
            addSubview(restoreGlass)
        } else {
            restoreButton.backgroundColor = UIColor(mtHex: style.glassTintHex, alpha: 0.25)
            restoreButton.layer.cornerRadius = 18
            restoreButton.layer.cornerCurve = .continuous
            restoreButton.contentEdgeInsets = UIEdgeInsets(top: 8, left: 16, bottom: 8, right: 16)
        }
        restoreButton.addTarget(self, action: #selector(restoreTapped), for: .touchUpInside)
        addSubview(restoreButton)

        if switcherStyle == .spatialGlass {
            countBadge.text = "\(cards.count)"
            countBadge.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: UIFont.systemFont(ofSize: 13, weight: .semibold))
            countBadge.adjustsFontForContentSizeCategory = true
            countBadge.textColor = ink
            countBadge.textAlignment = .center
            countBadge.backgroundColor = UIColor(mtHex: effectiveStyle.isLight ? 0xFFFFFF : 0x1B1E24, alpha: 0.35)
            countBadge.layer.cornerRadius = 15
            countBadge.layer.cornerCurve = .continuous
            countBadge.clipsToBounds = true
            addSubview(countBadge)
        }

        bar.clipsToBounds = true
        bar.layer.cornerCurve = .continuous
        addSubview(bar)
        buttons.axis = .horizontal
        buttons.distribution = .fillEqually
        buttons.spacing = isDeck ? 4 : 6
        buttons.semanticContentAttribute = direction
        bar.contentView.addSubview(buttons)
        if isDeck {
            for event in MTLayout.deckDockOrder {
                buttons.addArrangedSubview(makeButton(for: event, ink: ink, enabled: event != .closeAllTapped || !cards.isEmpty))
            }
        } else {
            for event in MTLayout.buttonOrder {
                buttons.addArrangedSubview(makeButton(for: event, ink: ink, enabled: event != .closeAllTapped || !cards.isEmpty))
            }
        }

        leavingLabel.isHidden = true
        leavingLabel.textColor = ink
        leavingLabel.font = .preferredFont(forTextStyle: .title3)
        leavingLabel.textAlignment = .center
        leavingLabel.numberOfLines = 0
        addSubview(leavingLabel)

        if isDeck {
            let tap = UITapGestureRecognizer(target: self, action: #selector(backgroundTapped))
            tap.delegate = self
            scroll.addGestureRecognizer(tap)
            scroll.delegate = self
        }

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
        let deck = switcherStyle.isDeck
        var config = UIButton.Configuration.plain()
        config.image = UIImage(systemName: symbol)
        config.imagePlacement = deck ? .leading : .top
        config.imagePadding = deck ? 6 : 4
        config.title = MTStrings.t(key, language)
        config.baseForegroundColor = event == .closeAllTapped
            ? (switcherStyle == .coverFlow ? MTDeckPalette.coral : UIColor.systemRed)
            : ink
        let textStyle: UIFont.TextStyle = deck ? .subheadline : .caption1
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attrs in
            var a = attrs
            a.font = UIFont.preferredFont(forTextStyle: textStyle)
            return a
        }
        let button = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in
            self?.onEvent?(event)
        })
        button.isEnabled = enabled
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.titleLabel?.numberOfLines = 1
        button.titleLabel?.minimumScaleFactor = 0.7
        return button
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if switcherStyle.isDeck { layoutDeck() } else { layoutClassic() }
    }

    // MARK: Classic strip (Mirsa 3.4 default)

    private func layoutClassic() {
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

    // MARK: Glass decks (Spatial Liquid Glass and Cover Flow)

    private func updateDeckGradientColors() {
        let colors: [UIColor]
        if switcherStyle == .coverFlow {
            colors = [UIColor(mtHex: 0x0D0D10), UIColor(mtHex: 0x14161B), UIColor(mtHex: 0x1B1E24)]
        } else if style.isLight {
            colors = [UIColor(mtHex: 0xF7F9FC), UIColor(mtHex: 0xE9EEF5), UIColor(mtHex: 0xDDE6F0)]
        } else {
            colors = [UIColor(mtHex: 0x15181E), UIColor(mtHex: 0x101318), UIColor(mtHex: 0x0A0C10)]
        }
        deckGradient.colors = colors.map { $0.cgColor }
        deckGradient.locations = [0, 0.55, 1]
        deckBackdrop.contentView.backgroundColor = switcherStyle == .coverFlow
            ? UIColor(mtHex: 0x0D0D10, alpha: 0.25)
            : (style.isLight ? UIColor(mtHex: 0xFFFFFF, alpha: 0.25) : UIColor(mtHex: 0x000000, alpha: 0.25))
    }

    private func layoutDeck() {
        isLayingOutDeck = true
        defer { isLayingOutDeck = false }
        let safe = safeAreaInsets
        let side: CGFloat = 20
        let rtl = language.isRTL
        let isSpatial = switcherStyle == .spatialGlass
        deckBackdrop.frame = bounds
        deckGradient.frame = deckBackdrop.contentView.bounds
        deckDim.frame = bounds
        updateDeckGradientColors()

        let titleH: CGFloat = 30
        let titleY = safe.top + 10
        let titleSize = titleLabel.sizeThatFits(CGSize(width: bounds.width - side * 2 - 44, height: 44))
        let titleW = min(titleSize.width, bounds.width - side * 2 - 44)
        let titleX = rtl ? bounds.width - side - titleW : side
        titleLabel.frame = CGRect(x: titleX, y: titleY, width: titleW, height: titleH)
        if isSpatial {
            let b: CGFloat = 30
            countBadge.frame = CGRect(x: rtl ? titleLabel.frame.minX - 8 - b : titleLabel.frame.maxX + 8,
                                      y: titleY + (titleH - b) / 2, width: b, height: b)
        }

        let barHeight: CGFloat = 66
        bar.frame = CGRect(x: side, y: bounds.height - safe.bottom - barHeight - 10, width: bounds.width - side * 2, height: barHeight)
        bar.layer.cornerRadius = barHeight / 2
        buttons.frame = bar.contentView.bounds.insetBy(dx: 10, dy: 6)

        let restoreSize = restoreButton.sizeThatFits(CGSize(width: bounds.width - side * 2, height: 60))
        let restoreW = min(bounds.width - side * 2, restoreSize.width + 8)
        let restoreH: CGFloat = 44
        restoreButton.frame = CGRect(x: (bounds.width - restoreW) / 2, y: bar.frame.minY - restoreH - 14,
                                     width: restoreW, height: restoreH)
        restoreGlass.frame = restoreButton.frame

        let top = titleLabel.frame.maxY + 8
        let bottom = (restoreButton.isHidden ? bar.frame.minY : restoreButton.frame.minY) - 12
        let availH = max(80, bottom - top)
        let widthFraction = CGFloat(isSpatial ? MTLayout.spatialCardWidthFraction : MTLayout.coverFlowCardWidthFraction)
        let cardWidth = min(bounds.width - (isSpatial ? 30 : 40), bounds.width * widthFraction)
        let cardAspect = CGFloat(isSpatial ? MTLayout.spatialCardAspect : MTLayout.coverFlowCardAspect)
        let stepFraction = CGFloat(isSpatial ? MTLayout.spatialDeckStepFraction : MTLayout.coverFlowDeckStepFraction)
        deckStep = max(cardWidth * stepFraction, 1)
        let capsuleBlock: CGFloat = isSpatial ? 56 : 62
        let cardH: CGFloat
        if isSpatial {
            cardH = min(cardWidth * cardAspect, max(120, availH - capsuleBlock - 16))
        } else {
            cardH = min(cardWidth * cardAspect, max(120, (availH - capsuleBlock) / 1.5))
        }
        let totalH: CGFloat = isSpatial ? (capsuleBlock + cardH) : (cardH * 1.5 + capsuleBlock)
        scroll.frame = CGRect(x: 0, y: top, width: bounds.width, height: availH)
        let count = deckIDs.count
        let contentW = max(bounds.width, CGFloat(max(0, count - 1)) * deckStep + bounds.width)
        scroll.contentSize = CGSize(width: contentW, height: availH)
        let y0 = max(0, (availH - totalH) / 2)
        for (logicalIndex, id) in deckIDs.enumerated() {
            guard let v = cardViews[id] else { continue }
            let physical = rtl ? (count - 1 - logicalIndex) : logicalIndex
            let centerX = bounds.width / 2 + CGFloat(physical) * deckStep
            v.size = CGSize(width: cardWidth, height: totalH)
            v.deckCardHeight = cardH
            v.deckCapsuleArea = capsuleBlock
            v.frame = CGRect(x: centerX - cardWidth / 2, y: y0, width: cardWidth, height: totalH)
        }
        if !didPlaceDeck, bounds.width > 0 {
            didPlaceDeck = true
            deckFocusLogical = 0
        }
        deckFocusLogical = min(max(deckFocusLogical, 0), max(0, count - 1))
        let physicalFocus = rtl ? (count - 1 - deckFocusLogical) : deckFocusLogical
        let offsetX = count > 0 ? CGFloat(max(0, physicalFocus)) * deckStep : 0
        if count > 0, abs(scroll.contentOffset.x - offsetX) > 0.5 {
            scroll.contentOffset = CGPoint(x: offsetX, y: 0)
        }
        updateDeckFocus()
        emptyLabel.frame = CGRect(x: side, y: scroll.frame.midY - 12, width: bounds.width - side * 2, height: 24)
        leavingLabel.frame = bounds.insetBy(dx: 32, dy: bounds.height * 0.35)
    }

    private func updateDeckFocus() {
        guard switcherStyle.isDeck, bounds.width > 0 else { return }
        let focusX = scroll.contentOffset.x + scroll.bounds.width / 2
        var distances: [(MTCardView, CGFloat)] = []
        for id in deckIDs {
            guard let v = cardViews[id] else { continue }
            let d = (v.center.x - focusX) / max(deckStep, 1)
            v.applyDeckFocus(distance: d)
            distances.append((v, abs(d)))
        }
        for (v, _) in distances.sorted(by: { $0.1 > $1.1 }) {
            scroll.bringSubviewToFront(v)
        }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === scroll, switcherStyle.isDeck, !isLayingOutDeck, deckStep > 0 else { return }
        let count = deckIDs.count
        guard count > 0 else { return }
        let physical = min(max(Int((scroll.contentOffset.x / deckStep).rounded()), 0), count - 1)
        deckFocusLogical = language.isRTL ? (count - 1 - physical) : physical
        updateDeckFocus()
    }

    /// The deck's background tap dismisses the switcher, but taps on a card belong to it.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        var v: UIView? = touch.view
        while let cur = v {
            if cur is MTCardView { return false }
            v = cur.superview
        }
        return true
    }

    func updateLiveImage(_ image: UIImage, appID: String) { cardViews[appID]?.setImage(image) }

    func removeCard(_ id: String) {
        guard let v = cardViews.removeValue(forKey: id) else { return }
        countBadge.text = "\(cardViews.count)"
        if switcherStyle.isDeck {
            if let i = deckIDs.firstIndex(of: id) { deckIDs.remove(at: i) }
            if deckFocusLogical >= deckIDs.count { deckFocusLogical = max(0, deckIDs.count - 1) }
            UIView.animate(withDuration: 0.25, animations: {
                v.alpha = 0
                v.transform = CGAffineTransform(scaleX: 0.92, y: 0.92)
            }) { _ in
                v.removeFromSuperview()
                self.emptyLabel.isHidden = self.cardViews.count > 1
                self.setNeedsLayout()
            }
            return
        }
        UIView.animate(withDuration: 0.25, animations: { v.isHidden = true; self.stack.layoutIfNeeded() }) { _ in
            v.removeFromSuperview()
            self.emptyLabel.isHidden = self.cardViews.count > 1
            self.setNeedsLayout()
        }
    }

    func showRestoreOffer(_ record: MTRestoreRecord?) {
        restoreID = record?.appID
        restoreGlass.isHidden = true
        guard let record, record.reason != .resume else { restoreButton.isHidden = true; setNeedsLayout(); return }
        restoreButton.setTitle(MTStrings.f(.restoreOffer, language, record.name) + " · " + MTStrings.t(.restore, language), for: .normal)
        restoreButton.isHidden = false
        restoreGlass.isHidden = !switcherStyle.isDeck
        setNeedsLayout()
    }

    func showLeaving(_ text: String) {
        isUserInteractionEnabled = false
        scroll.isHidden = true
        bar.isHidden = true
        restoreButton.isHidden = true
        restoreGlass.isHidden = true
        emptyLabel.isHidden = true
        countBadge.isHidden = true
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

enum MTCardPresentation: Equatable {
    case classic
    case spatialCapsule
    case coverFlow
}

@MainActor
final class MTCardView: UIView, UIGestureRecognizerDelegate {
    var onTap: ((String) -> Void)?
    var onClose: ((String) -> Void)?
    var size: CGSize = .zero { didSet { invalidateIntrinsicContentSize(); setNeedsLayout() } }
    /// Image area height inside a deck card's bounds (set by the switcher before layout).
    var deckCardHeight: CGFloat = 0 { didSet { setNeedsLayout() } }
    /// Height of the floating capsule area above (Spatial) or label block below (Cover Flow).
    var deckCapsuleArea: CGFloat = 0 { didSet { setNeedsLayout() } }

    private let appID: String
    private let presentation: MTCardPresentation
    private let isLive: Bool
    private let style: MTThemeStyle
    private let imageView = UIImageView()
    private let nameLabel = UILabel()
    private let badge = UILabel()
    private let holder = UIView()
    private let veil = UIView()
    private let reflectionClip = UIView()
    private let reflectionView = UIImageView()
    private let reflectionMask = CAGradientLayer()
    private var capsule: UIVisualEffectView?
    private let iconView = UIImageView()
    private let dotView = UIView()
    private let panGesture = UIPanGestureRecognizer()
    private let cardCornerRadius: CGFloat = CGFloat(MTLayout.deckCardCornerRadius)

    init(card: MTCard, style: MTThemeStyle, language: MTLanguage, image: UIImage?,
         presentation: MTCardPresentation = .classic, icon: UIImage? = nil) {
        appID = card.appID
        self.presentation = presentation
        isLive = card.isLive
        self.style = style
        super.init(frame: .zero)
        semanticContentAttribute = language.isRTL ? .forceRightToLeft : .forceLeftToRight
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.layer.cornerCurve = .continuous
        imageView.image = image
        nameLabel.text = card.name
        nameLabel.adjustsFontForContentSizeCategory = true
        nameLabel.textAlignment = .natural
        badge.text = MTStrings.t(card.isLive ? .live : .suspended, language)
        badge.adjustsFontForContentSizeCategory = true
        badge.textAlignment = .natural

        switch presentation {
        case .classic:
            imageView.layer.cornerRadius = 22
            imageView.backgroundColor = UIColor(mtHex: style.glassTintHex, alpha: 0.35)
            imageView.layer.borderWidth = card.isLive ? 1.5 : 0.5
            imageView.layer.borderColor = (card.isLive ? UIColor(mtHex: style.accentHex) : UIColor(mtHex: style.inkHex, alpha: 0.2)).cgColor
            nameLabel.textColor = UIColor(mtHex: style.inkHex)
            nameLabel.font = .preferredFont(forTextStyle: .subheadline)
            badge.textColor = card.isLive ? UIColor(mtHex: style.accentHex) : UIColor(mtHex: style.secondaryInkHex)
            badge.font = .preferredFont(forTextStyle: .caption2)
            addSubview(imageView)
            addSubview(nameLabel)
            addSubview(badge)

        case .spatialCapsule:
            configureDeckChrome(isLight: style.isLight, cover: false)
            addSubview(holder)
            let cap = MTGlass.makeView(style: style, clear: false, interactive: false)
            cap.clipsToBounds = true
            cap.layer.cornerCurve = .continuous
            cap.layer.borderWidth = 1
            cap.layer.borderColor = UIColor(mtHex: style.isLight ? 0x000000 : 0xFFFFFF,
                                            alpha: style.isLight ? 0.12 : 0.28).cgColor
            cap.isUserInteractionEnabled = false
            iconView.contentMode = .scaleAspectFill
            iconView.clipsToBounds = true
            iconView.layer.cornerCurve = .continuous
            iconView.image = icon ?? UIImage(systemName: "app.fill")
            iconView.tintColor = UIColor(mtHex: style.secondaryInkHex)
            iconView.backgroundColor = UIColor(mtHex: style.isLight ? 0xFFFFFF : 0x1A1D22, alpha: 0.85)
            nameLabel.textColor = UIColor(mtHex: style.inkHex)
            nameLabel.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: UIFont.systemFont(ofSize: 15, weight: .semibold))
            badge.textColor = card.isLive ? MTDeckPalette.liveGreen : UIColor(mtHex: style.secondaryInkHex)
            badge.font = .preferredFont(forTextStyle: .caption2)
            dotView.backgroundColor = MTDeckPalette.liveGreen
            dotView.layer.cornerRadius = 3
            dotView.isHidden = !card.isLive
            cap.contentView.addSubview(iconView)
            cap.contentView.addSubview(nameLabel)
            cap.contentView.addSubview(dotView)
            cap.contentView.addSubview(badge)
            capsule = cap
            addSubview(cap)

        case .coverFlow:
            configureDeckChrome(isLight: false, cover: true)
            addSubview(holder)
            reflectionClip.clipsToBounds = true
            reflectionClip.layer.cornerRadius = cardCornerRadius
            reflectionView.contentMode = .scaleAspectFill
            reflectionView.clipsToBounds = true
            reflectionView.layer.cornerRadius = cardCornerRadius
            reflectionView.layer.cornerCurve = .continuous
            reflectionView.image = image
            reflectionView.transform = CGAffineTransform(scaleX: 1, y: -1)
            reflectionMask.colors = [UIColor.white.withAlphaComponent(0.55).cgColor, UIColor.clear.cgColor]
            reflectionMask.locations = [0, 1]
            reflectionClip.layer.mask = reflectionMask
            reflectionClip.addSubview(reflectionView)
            nameLabel.textColor = UIColor(mtHex: style.inkHex)
            nameLabel.font = UIFontMetrics(forTextStyle: .title2).scaledFont(for: UIFont.systemFont(ofSize: 23, weight: .bold))
            nameLabel.textAlignment = .center
            badge.textColor = card.isLive ? MTDeckPalette.liveGreen : UIColor(mtHex: style.secondaryInkHex)
            badge.font = .preferredFont(forTextStyle: .subheadline)
            badge.textAlignment = .center
            dotView.backgroundColor = card.isLive ? MTDeckPalette.liveGreen : UIColor(mtHex: style.secondaryInkHex, alpha: 0.6)
            dotView.layer.cornerRadius = 4.5
            dotView.isHidden = !card.isLive
            addSubview(reflectionClip)
            addSubview(dotView)
            addSubview(nameLabel)
            addSubview(badge)
        }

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
        panGesture.addTarget(self, action: #selector(panned(_:)))
        panGesture.delegate = self
        panGesture.cancelsTouchesInView = false
        addGestureRecognizer(panGesture)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func configureDeckChrome(isLight: Bool, cover: Bool) {
        imageView.layer.cornerRadius = cardCornerRadius
        imageView.backgroundColor = cover ? UIColor(mtHex: 0x101216)
            : (isLight ? UIColor(mtHex: 0xF3F5F8) : UIColor(mtHex: 0x121419))
        imageView.layer.borderWidth = cover ? 1.0 : 1.4
        imageView.layer.borderColor = (cover ? UIColor(mtHex: 0xFFFFFF, alpha: 0.22)
                                           : UIColor(mtHex: 0xFFFFFF, alpha: isLight ? 0.90 : 0.35)).cgColor
        holder.clipsToBounds = false
        holder.layer.shadowColor = UIColor.black.cgColor
        holder.layer.shadowOpacity = cover ? 0.55 : (isLight ? 0.22 : 0.55)
        holder.layer.shadowRadius = cover ? 22 : 26
        holder.layer.shadowOffset = CGSize(width: 0, height: cover ? 12 : 16)
        holder.addSubview(imageView)
        veil.backgroundColor = cover ? UIColor(mtHex: 0x0D0D10, alpha: 0.85)
            : UIColor(mtHex: isLight ? 0xFFFFFF : 0x0B0D10, alpha: 0.85)
        veil.alpha = 0
        veil.isUserInteractionEnabled = false
        holder.addSubview(veil)
    }

    override var intrinsicContentSize: CGSize { size }

    override func layoutSubviews() {
        super.layoutSubviews()
        switch presentation {
        case .classic:
            let labelHeight: CGFloat = 40
            imageView.frame = CGRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - labelHeight))
            let rtl = semanticContentAttribute == .forceRightToLeft
            nameLabel.textAlignment = rtl ? .right : .left
            badge.textAlignment = rtl ? .right : .left
            nameLabel.frame = CGRect(x: 4, y: imageView.frame.maxY + 4, width: bounds.width - 8, height: 20)
            badge.frame = CGRect(x: 4, y: nameLabel.frame.maxY, width: bounds.width - 8, height: 16)

        case .spatialCapsule:
            let w = bounds.width
            let capArea = deckCapsuleArea > 0 ? deckCapsuleArea : 56
            let cardH = deckCardHeight > 0 ? deckCardHeight : max(80, bounds.height - capArea)
            holder.frame = CGRect(x: 0, y: bounds.height - cardH, width: w, height: cardH)
            imageView.frame = holder.bounds
            veil.frame = holder.bounds
            veil.layer.cornerRadius = cardCornerRadius
            veil.layer.cornerCurve = .continuous
            veil.clipsToBounds = true
            holder.layer.shadowPath = UIBezierPath(roundedRect: holder.bounds, cornerRadius: cardCornerRadius).cgPath
            layoutSpatialCapsule(width: w)

        case .coverFlow:
            let w = bounds.width
            let capArea = deckCapsuleArea > 0 ? deckCapsuleArea : 62
            let cardH = deckCardHeight > 0 ? deckCardHeight : max(80, (bounds.height - capArea) / 1.5)
            holder.frame = CGRect(x: 0, y: 0, width: w, height: cardH)
            imageView.frame = holder.bounds
            veil.frame = holder.bounds
            veil.layer.cornerRadius = cardCornerRadius
            veil.layer.cornerCurve = .continuous
            veil.clipsToBounds = true
            holder.layer.shadowPath = UIBezierPath(roundedRect: holder.bounds, cornerRadius: cardCornerRadius).cgPath
            let reflTop = cardH + 2
            let reflH = max(cardH * 0.42, (bounds.height - capArea) - cardH)
            reflectionClip.frame = CGRect(x: 0, y: reflTop, width: w, height: reflH)
            reflectionMask.frame = CGRect(x: 0, y: 0, width: w, height: reflH)
            reflectionView.bounds = CGRect(x: 0, y: 0, width: w, height: cardH)
            reflectionView.center = CGPoint(x: w / 2, y: cardH / 2)
            layoutCoverFlowLabels(width: w, top: reflTop)
        }
    }

    private func layoutSpatialCapsule(width w: CGFloat) {
        guard let capsule else { return }
        let capH: CGFloat = 44
        let rtl = semanticContentAttribute == .forceRightToLeft
        let nameW = min(240, nameLabel.sizeThatFits(CGSize(width: 240, height: 22)).width)
        let badgeW = badge.sizeThatFits(CGSize(width: 160, height: 18)).width
        let statusW = badgeW + (isLive ? 10 : 0)
        let capW = min(max(120, w - 6), 8 + 30 + 8 + max(nameW, statusW) + 14)
        capsule.frame = CGRect(x: (w - capW) / 2, y: 0, width: capW, height: capH)
        capsule.layer.cornerRadius = capH / 2
        let iconSide: CGFloat = 30
        iconView.frame = CGRect(x: 8, y: (capH - iconSide) / 2, width: iconSide, height: iconSide)
        iconView.layer.cornerRadius = 8
        let textX = iconView.frame.maxX + 8
        let textW = capW - textX - 12
        nameLabel.textAlignment = rtl ? .right : .left
        nameLabel.frame = CGRect(x: textX, y: 5, width: textW, height: 18)
        let badgeH: CGFloat = 15
        let bW = max(20, min(badge.sizeThatFits(CGSize(width: textW, height: 16)).width, textW - (isLive ? 10 : 0)))
        badge.textAlignment = rtl ? .right : .left
        if isLive {
            let dotD: CGFloat = 6
            let dotX = rtl ? textX + textW - dotD : textX
            dotView.frame = CGRect(x: dotX, y: nameLabel.frame.maxY + 3 + (badgeH - dotD) / 2, width: dotD, height: dotD)
            dotView.layer.cornerRadius = dotD / 2
            let badgeX = rtl ? dotX - 4 - bW : dotX + dotD + 4
            badge.frame = CGRect(x: badgeX, y: nameLabel.frame.maxY + 3, width: bW, height: badgeH)
        } else {
            badge.frame = CGRect(x: rtl ? textX + textW - bW : textX, y: nameLabel.frame.maxY + 3, width: bW, height: badgeH)
        }
    }

    private func layoutCoverFlowLabels(width w: CGFloat, top: CGFloat) {
        let rtl = semanticContentAttribute == .forceRightToLeft
        let nameH: CGFloat = 30
        nameLabel.frame = CGRect(x: 8, y: top + 8, width: w - 16, height: nameH)
        let bW = min(badge.sizeThatFits(CGSize(width: 160, height: 20)).width, w - 40)
        let bH: CGFloat = 20
        let dotD: CGFloat = 9
        let total = bW + (isLive ? dotD + 5 : 0)
        let startX = (w - total) / 2
        if isLive {
            let dotX = rtl ? startX + bW + 5 : startX
            dotView.frame = CGRect(x: dotX, y: nameLabel.frame.maxY + 4 + (bH - dotD) / 2, width: dotD, height: dotD)
            dotView.layer.cornerRadius = dotD / 2
            badge.frame = CGRect(x: rtl ? startX : startX + dotD + 5, y: nameLabel.frame.maxY + 4, width: bW, height: bH)
        } else {
            badge.frame = CGRect(x: startX, y: nameLabel.frame.maxY + 4, width: bW, height: bH)
        }
    }

    func setImage(_ image: UIImage) {
        imageView.image = image
        if presentation == .coverFlow { reflectionView.image = image }
    }

    /// Places this card in the fan: 0 is the focused front card, ±1 the neighbours.
    func applyDeckFocus(distance: CGFloat) {
        guard presentation != .classic else { return }
        let d = max(-2.6, min(2.6, distance))
        let a = abs(d)
        let spatial = presentation == .spatialCapsule
        let visibleRange = CGFloat(spatial ? MTLayout.spatialDeckVisibleRange : MTLayout.coverFlowDeckVisibleRange)
        let hidden = a > visibleRange
        holder.alpha = hidden ? 0 : 1
        holder.isHidden = hidden
        var t = CATransform3DIdentity
        t.m34 = spatial ? -1.0 / 1100.0 : -1.0 / 620.0
        t = CATransform3DRotate(t, d * (spatial ? 0.42 : 0.92), 0, 1, 0)
        if spatial { t = CATransform3DRotate(t, -d * 0.045, 0, 0, 1) }
        let scale = spatial ? max(0.68, 1 - a * 0.14) : max(0.74, 1 - a * 0.07)
        t = CATransform3DScale(t, scale, scale, 1)
        t = CATransform3DTranslate(t, -d * (spatial ? 8 : 14), a * (spatial ? 6 : 0), 0)
        holder.layer.transform = hidden ? CATransform3DIdentity : t
        veil.alpha = hidden ? 0 : min(0.6, a * (spatial ? 0.34 : 0.42))
        if spatial {
            capsule?.alpha = hidden ? 0 : max(0.45, 1 - a * 0.28)
            capsule?.transform = CGAffineTransform(scaleX: max(0.86, 1 - a * 0.1), y: max(0.86, 1 - a * 0.1))
        } else {
            reflectionClip.isHidden = false
            reflectionClip.alpha = hidden ? 0 : max(0, 0.62 - a * 0.5)
            let labelAlpha: CGFloat = a > 0.8 ? 0 : max(0, 1 - a * 1.1)
            nameLabel.alpha = labelAlpha
            badge.alpha = labelAlpha
            dotView.alpha = labelAlpha
            nameLabel.isHidden = a > 0.8
            badge.isHidden = a > 0.8
            dotView.isHidden = a > 0.8 || !isLive
        }
        layer.zPosition = -a * 10
        isUserInteractionEnabled = !hidden
        accessibilityElementsHidden = a > 1.1
    }

    @objc private func tapped() { onTap?(appID) }

    /// Only vertical drags belong to the card (swipe up to close). Horizontal drags are
    /// left to the switcher so swiping between apps works on top of a card too.
    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if let pan = gestureRecognizer as? UIPanGestureRecognizer, pan === panGesture {
            let v = pan.velocity(in: self)
            return abs(v.y) > abs(v.x) * 1.2
        }
        return true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }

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
