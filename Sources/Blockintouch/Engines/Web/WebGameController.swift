// The game's screen: one web view filling the iPad, and nothing of a browser. The page can't go
// anywhere but the player's own build, the system's edges wait for a second swipe, and if iPadOS
// takes the page's process away it is started again.

#if canImport(UIKit)
import AVFoundation
import GameController
import SafariServices
import UIKit
import WebKit

@MainActor
final class WebGameController: UIViewController, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate, WKScriptMessageHandler {
    struct Game {
        var name: String
        var page: URL
        var token: String
        var options: WebOptions
        /// The page script, with the server to join when a restart should go back to one.
        var script: (_ join: String?) throws -> String
    }

    /// Called once, after the screen has closed.
    var onExit: () -> Void = {}
    private let game: Game
    private let web: WKWebView
    private let back = UIButton(type: .system)
    private let notice = UILabel()
    private var cover: UIView?
    private var locked = false
    /// The page's typing bar: nil while closed, true when the game's field is at the bottom (chat).
    private var typingLow: Bool?
    private var keyboardCover: CGFloat = 0
    private var server = ""
    private var crashes: [Date] = []
    private var leaving = false
    private var observers: [NSObjectProtocol] = []
    private var stats: Timer?
    private let haptic = UIImpactFeedbackGenerator(style: .light)
    private var mouseLink: CADisplayLink?
    private var mouseDelta = CGPoint.zero
    private var scrolled: Float = 0
    private var mouseAttached = false
    private var downloads: [ObjectIdentifier: URL] = [:]

    init(game: Game, web: WKWebView) {
        self.game = game
        self.web = web
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
        modalTransitionStyle = .crossDissolve
        isModalInPresentation = true
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: - the screen

    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { game.options.hideHomeBar }
    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { .all }
    override var prefersPointerLocked: Bool { locked && GCMouse.current != nil }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .all }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        web.navigationDelegate = self
        web.uiDelegate = self
        web.isOpaque = false
        web.backgroundColor = .black
        web.allowsLinkPreview = false
        web.allowsBackForwardNavigationGestures = false
        web.isInspectable = game.options.debugLogs
        let scroll = web.scrollView
        scroll.isScrollEnabled = false
        scroll.bounces = false
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.minimumZoomScale = 1
        scroll.maximumZoomScale = 1
        scroll.pinchGestureRecognizer?.isEnabled = false
        web.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(web)
        NSLayoutConstraint.activate([
            web.topAnchor.constraint(equalTo: view.topAnchor), web.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            web.leadingAnchor.constraint(equalTo: view.leadingAnchor), web.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        addBackButton()
        addNotice()
        web.configuration.userContentController.add(WeakHandler(self), name: "bt")
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard observers.isEmpty else { return }
        startAudio()
        watch()
        load(join: nil)
        if game.options.showStats {
            stats = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.sendMemory() }
            }
        }
        setNeedsStatusBarAppearanceUpdate()
        setNeedsUpdateOfHomeIndicatorAutoHidden()
        setNeedsUpdateOfScreenEdgesDeferringSystemGestures()
    }

    private func load(join: String?) {
        do {
            let controller = web.configuration.userContentController
            controller.removeAllUserScripts()
            controller.addUserScript(WKUserScript(source: try game.script(join), injectionTime: .atDocumentStart, forMainFrameOnly: true))
            web.load(URLRequest(url: game.page))
            web.becomeFirstResponder()
        } catch {
            show(error.localizedDescription)
        }
    }

    private func addBackButton() {
        var style = UIButton.Configuration.filled()
        style.title = "Launcher"
        style.image = UIImage(systemName: "chevron.backward")
        style.imagePadding = 6
        style.baseBackgroundColor = UIColor(white: 0.1, alpha: 0.75)
        style.baseForegroundColor = .white
        style.cornerStyle = .medium
        back.configuration = style
        back.addAction(UIAction { [weak self] _ in self?.askToLeave() }, for: .touchUpInside)
        back.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(back)
        NSLayoutConstraint.activate([
            back.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            back.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 10),
        ])
    }

    private func addNotice() {
        notice.font = .preferredFont(forTextStyle: .subheadline)
        notice.textColor = .white
        notice.backgroundColor = UIColor(white: 0.08, alpha: 0.92)
        notice.textAlignment = .center
        notice.numberOfLines = 0
        notice.layer.cornerRadius = 10
        notice.clipsToBounds = true
        notice.alpha = 0
        notice.isUserInteractionEnabled = false
        notice.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(notice)
        NSLayoutConstraint.activate([
            notice.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -90),
            notice.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            notice.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, multiplier: 0.8),
            notice.widthAnchor.constraint(greaterThanOrEqualToConstant: 280),
            notice.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
    }

    private func show(_ text: String) {
        notice.text = "  \(text)  "
        view.bringSubviewToFront(notice)
        UIView.animate(withDuration: 0.25) { self.notice.alpha = 1 }
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(hideNotice), object: nil)
        perform(#selector(hideNotice), with: nil, afterDelay: 7)
    }

    @objc private func hideNotice() {
        UIView.animate(withDuration: 0.4) { self.notice.alpha = 0 }
    }

    // MARK: - leaving

    private func askToLeave() {
        guard presentedViewController == nil else { return }
        let alert = UIAlertController(title: "Leave the game?",
                                      message: "In singleplayer, “Save and Quit to Title” first is the safest way out.",
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Stay", style: .cancel))
        alert.addAction(UIAlertAction(title: "Leave", style: .destructive) { [weak self] _ in self?.leave() })
        present(alert, animated: true)
    }

    /// Opens the pause menu (which saves the world), gives it a moment, then closes.
    private func leave() {
        guard !leaving else { return }
        leaving = true
        run("window.__btNative && window.__btNative.pause()")
        let spinner = UIActivityIndicatorView(style: .large)
        spinner.color = .white
        spinner.startAnimating()
        let shade = UIView(frame: view.bounds)
        shade.backgroundColor = UIColor(white: 0, alpha: 0.6)
        shade.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        spinner.center = CGPoint(x: shade.bounds.midX, y: shade.bounds.midY)
        spinner.autoresizingMask = [.flexibleTopMargin, .flexibleBottomMargin, .flexibleLeftMargin, .flexibleRightMargin]
        shade.addSubview(spinner)
        view.addSubview(shade)
        cover = shade
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.close() }
    }

    private func close() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        stats?.invalidate()
        detachMouse()
        web.navigationDelegate = nil
        web.uiDelegate = nil
        NSObject.cancelPreviousPerformRequests(withTarget: self)
        web.stopLoading()
        web.configuration.userContentController.removeScriptMessageHandler(forName: "bt")
        web.configuration.userContentController.removeAllUserScripts()
        web.loadHTMLString("", baseURL: nil) // the game stops now, not when the view is freed
        web.removeFromSuperview() // ends the page's process, and its sound
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        let done = onExit
        onExit = {}
        if let presentingViewController {
            presentingViewController.dismiss(animated: true, completion: done)
        } else {
            done()
        }
    }

    // MARK: - app state and audio

    private func startAudio() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default)
        try? session.setActive(true)
    }

    private func watch() {
        let center = NotificationCenter.default
        func on(_ name: Notification.Name, _ body: @escaping @MainActor (Notification) -> Void) {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { note in
                MainActor.assumeIsolated { body(note) }
            })
        }
        on(UIApplication.willResignActiveNotification) { [weak self] _ in self?.saveNow() }
        on(UIApplication.didBecomeActiveNotification) { [weak self] _ in
            guard let self else { return }
            startAudio()
            run("window.__btNative && window.__btNative.resumeAudio()")
            // iOS may have closed the local server while the app slept
            Task { try? await WebServerHost.shared.start() }
        }
        on(AVAudioSession.interruptionNotification) { [weak self] note in
            guard let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  type == AVAudioSession.InterruptionType.ended.rawValue else { return }
            self?.startAudio()
            self?.run("window.__btNative && window.__btNative.resumeAudio()")
        }
        for name in [Notification.Name.GCMouseDidConnect, .GCMouseDidDisconnect, .GCMouseDidBecomeCurrent,
                     UIPointerLockState.didChangeNotification] {
            on(name) { [weak self] _ in self?.updatePointer() }
        }
        on(UIResponder.keyboardWillChangeFrameNotification) { [weak self] note in self?.keyboardMoved(note) }
        // WebKit may scroll the page to the field by itself; the lift below is the only movement wanted
        on(UIResponder.keyboardDidChangeFrameNotification) { [weak self] _ in self?.web.scrollView.contentOffset = .zero }
    }

    /// The pause menu makes the game save; a few seconds in the background let it finish.
    private func saveNow() {
        let background = BackgroundTime("Saving the world")
        run("window.__btNative && window.__btNative.pause()")
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { MainActor.assumeIsolated { background.end() } }
    }

    private func run(_ script: String) { web.evaluateJavaScript(script, completionHandler: nil) }

    // MARK: - the on-screen keyboard

    private func keyboardMoved(_ note: Notification) {
        guard let end = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect,
              let screen = view.window?.screen else { return }
        let frame = view.convert(end, from: screen.coordinateSpace)
        // a docked keyboard only: a floating one can be dragged out of the way
        let docked = frame.maxY >= view.bounds.maxY - 1 && frame.width >= view.bounds.width - 1
        keyboardCover = docked ? min(max(view.bounds.maxY - frame.minY, 0), view.bounds.height) : 0
        liftForKeyboard()
    }

    /// Moves the game up so a field at its bottom sits above the keyboard. The view keeps its size: a
    /// resize makes the game rebuild its screen, which empties the field being typed into.
    private func liftForKeyboard() {
        let lift = typingLow == true ? keyboardCover : 0
        UIView.animate(withDuration: 0.25) { self.web.transform = CGAffineTransform(translationX: 0, y: -lift) }
        web.scrollView.contentOffset = .zero
        let height = view.bounds.height
        if height > 0 { run("window.__btNative && window.__btNative.keyboard(\(Double(lift / height)))") }
    }

    // MARK: - messages from the page

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let body = message.body as? [String: Any], let type = body["t"] as? String else { return }
        switch type {
        case "lock":
            locked = body["on"] as? Bool ?? false
            back.isHidden = locked || typingLow != nil
            updatePointer()
        case "typing":
            typingLow = body["on"] as? Bool == true ? body["low"] as? Bool ?? false : nil
            back.isHidden = locked || typingLow != nil // it would sit over the start of the typed text
            liftForKeyboard()
        case "haptic":
            haptic.impactOccurred()
        case "log":
            for line in (body["lines"] as? [[String: Any]] ?? []).prefix(80) {
                let text = String((line["text"] as? String ?? "").prefix(2000))
                switch line["level"] as? String {
                case "error": Log.error(.web, text)
                case "warn": Log.notice(.web, text)
                default: Log.info(.web, text)
                }
            }
        case "server":
            server = body["addr"] as? String ?? ""
        case "filesBlocked":
            show("File picking is off for this installation. Turn it on in its Java (Web) settings.")
        case "contextLost":
            restart(reason: "The graphics were reset.")
        default:
            break
        }
    }

    private func sendMemory() {
        guard UIApplication.shared.applicationState == .active else { return }
        var text = ""
        if let bytes = Self.footprint(of: web) { text = "game \(bytes >> 20) MB · " }
        text += "free \(os_proc_available_memory() >> 20) MB"
        web.callAsyncJavaScript("window.__btNative && window.__btNative.memory(text)", arguments: ["text": text],
                                in: nil, in: .page, completionHandler: nil)
    }

    /// The page process's memory, when the system lets the app ask; nil otherwise.
    private static func footprint(of web: WKWebView) -> UInt64? {
        let key = NSSelectorFromString("_webProcessIdentifier")
        guard web.responds(to: key), let pid = web.value(forKey: "_webProcessIdentifier") as? Int32, pid > 0,
              let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "proc_pid_rusage") else { return nil }
        typealias Usage = @convention(c) (Int32, Int32, UnsafeMutableRawPointer) -> Int32
        var buffer = [UInt64](repeating: 0, count: 64)
        let status = buffer.withUnsafeMutableBytes { unsafeBitCast(symbol, to: Usage.self)(pid, 2, $0.baseAddress!) }
        // rusage_info_v2: a 16-byte UUID, then 64-bit fields; the footprint is the eighth
        return status == 0 ? buffer[9] : nil
    }

    // MARK: - hardware mouse

    private func updatePointer() {
        setNeedsUpdateOfPrefersPointerLocked()
        // iPadOS may refuse the lock (Split View, Stage Manager); the page's own mouse events then stay in charge
        let granted = view.window?.windowScene?.pointerLockState?.isLocked ?? false
        if prefersPointerLocked && granted { attachMouse() } else { detachMouse() }
    }

    private func attachMouse() {
        guard !mouseAttached, let input = GCMouse.current?.mouseInput else { return }
        mouseAttached = true
        run("window.__btNative && window.__btNative.mouse(true)")
        let link = CADisplayLink(target: WeakLink(self), selector: #selector(WeakLink.tick))
        link.isPaused = true
        link.add(to: .main, forMode: .common)
        mouseLink = link
        // GameController calls these on the main queue
        input.mouseMovedHandler = { [weak self] _, x, y in
            MainActor.assumeIsolated {
                self?.mouseDelta.x += CGFloat(x)
                self?.mouseDelta.y -= CGFloat(y)
                self?.mouseLink?.isPaused = false
            }
        }
        for (button, number) in [(input.leftButton, 0), (input.rightButton, 2), (input.middleButton, 1)] {
            button?.pressedChangedHandler = { [weak self] _, _, pressed in
                MainActor.assumeIsolated { self?.run("window.__btNative && window.__btNative.button(\(number), \(pressed))") }
            }
        }
        input.scroll.yAxis.valueChangedHandler = { [weak self] _, value in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.scrolled += value
                guard abs(self.scrolled) >= 1 else { return }
                self.run("window.__btNative && window.__btNative.wheel(\(self.scrolled > 0 ? -100 : 100))")
                self.scrolled = 0
            }
        }
    }

    private func detachMouse() {
        guard mouseAttached else { return }
        mouseAttached = false
        for mouse in GCMouse.mice() {
            mouse.mouseInput?.mouseMovedHandler = nil
            for button in [mouse.mouseInput?.leftButton, mouse.mouseInput?.rightButton, mouse.mouseInput?.middleButton] {
                button?.pressedChangedHandler = nil
            }
            mouse.mouseInput?.scroll.yAxis.valueChangedHandler = nil
        }
        mouseLink?.invalidate()
        mouseLink = nil
        run("window.__btNative && window.__btNative.mouse(false)")
    }

    /// At most one message a frame, and none while the mouse rests.
    fileprivate func sendMouse() {
        guard mouseDelta != .zero else {
            mouseLink?.isPaused = true
            return
        }
        run("window.__btNative && window.__btNative.look(\(Double(mouseDelta.x)), \(Double(mouseDelta.y)))")
        mouseDelta = .zero
    }

    // MARK: - the page stays the build

    private func isGame(_ url: URL) -> Bool {
        url.scheme == game.page.scheme && url.host == game.page.host && url.port == game.page.port
            && url.path.hasPrefix("/" + game.token + "/")
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, preferences: WKWebpagePreferences,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
        // Blockintouch's controls expect the desktop game; the build's own touch screen mode, a mobile one
        preferences.preferredContentMode = game.options.gameControls ? .mobile : .desktop
        guard let url = action.request.url else { return decisionHandler(.cancel, preferences) }
        if action.shouldPerformDownload { return decisionHandler(.download, preferences) }
        let inside = action.targetFrame?.isMainFrame == false && ["blob", "data", "about"].contains(url.scheme ?? "")
        if isGame(url) || inside { return decisionHandler(.allow, preferences) }
        decisionHandler(.cancel, preferences)
        offer(url)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = action.request.url { offer(url) }
        return nil
    }

    /// An outside link: only after the player says so, and in its own sheet.
    private func offer(_ url: URL) {
        guard ["http", "https"].contains(url.scheme ?? ""), url.host != nil, presentedViewController == nil else { return }
        let alert = UIAlertController(title: "Open this link?", message: String(url.absoluteString.prefix(300)), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Open", style: .default) { [weak self] _ in
            self?.present(SFSafariViewController(url: url), animated: true)
        })
        present(alert, animated: true)
    }

    func webViewDidClose(_ webView: WKWebView) { leave() }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        restart(reason: "iPadOS closed the game to free memory.")
    }

    private func restart(reason: String) {
        guard !leaving else { return }
        Log.notice(.web, reason + " Restarting it.")
        crashes = crashes.filter { $0.timeIntervalSinceNow > -300 } + [Date()]
        locked = false
        typingLow = nil
        back.isHidden = false
        liftForKeyboard()
        updatePointer()
        guard crashes.count < 3 else {
            let alert = UIAlertController(title: "The game keeps closing",
                                          message: reason + " Try a lower render distance, or close other apps.",
                                          preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "Back to Blockintouch", style: .default) { [weak self] _ in self?.close() })
            present(alert, animated: true)
            return
        }
        let rejoin = server.isEmpty ? nil : server
        Task { [weak self] in
            try? await WebServerHost.shared.start()
            self?.load(join: rejoin)
            self?.show(reason + (rejoin != nil ? " Reconnecting to your server."
                                 : " It restarted; open your world again. Saved worlds are safe."))
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        Log.error(.web, "Page didn't load: \(error.localizedDescription)")
        show("The game's page didn't load. Leave and try again.")
    }

    // MARK: - the page's dialogs

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping @MainActor () -> Void) {
        guard presentedViewController == nil, !leaving else { return completionHandler() }
        let alert = UIAlertController(title: nil, message: String(message.prefix(600)), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler() })
        present(alert, animated: true)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping @MainActor (Bool) -> Void) {
        guard presentedViewController == nil, !leaving else { return completionHandler(false) }
        let alert = UIAlertController(title: nil, message: String(message.prefix(600)), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in completionHandler(false) })
        alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler(true) })
        present(alert, animated: true)
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor (String?) -> Void) {
        guard presentedViewController == nil, !leaving else { return completionHandler(nil) }
        let alert = UIAlertController(title: nil, message: String(prompt.prefix(600)), preferredStyle: .alert)
        alert.addTextField { $0.text = defaultText }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in completionHandler(nil) })
        alert.addAction(UIAlertAction(title: "OK", style: .default) { [weak alert] _ in completionHandler(alert?.textFields?.first?.text) })
        present(alert, animated: true)
    }

    // the game has no use for the microphone or camera
    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo,
                 type: WKMediaCaptureType, decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void) {
        decisionHandler(.deny)
    }

    // MARK: - files the game saves (world exports, screenshots)

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String,
                  completionHandler: @escaping @MainActor (URL?) -> Void) {
        let file = Files.unused(Files.safeName(suggestedFilename, fallback: "Download"), in: AppPaths.ensure(WebSaves.downloads))
        downloads[ObjectIdentifier(download)] = file
        completionHandler(file)
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let file = downloads.removeValue(forKey: ObjectIdentifier(download)) else { return }
        show("Saved \(file.lastPathComponent) to Files → Blockintouch → Web Downloads.")
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        downloads[ObjectIdentifier(download)] = nil
        show("That file couldn't be saved.")
    }
}

/// WKUserContentController keeps its handlers alive; this keeps it from keeping the screen.
private final class WeakHandler: NSObject, WKScriptMessageHandler {
    private weak var target: WKScriptMessageHandler?
    init(_ target: WKScriptMessageHandler) { self.target = target }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(controller, didReceive: message)
    }
}

@MainActor
private final class WeakLink: NSObject {
    private weak var target: WebGameController?
    init(_ target: WebGameController) { self.target = target }
    @objc func tick() { target?.sendMouse() }
}
#endif
