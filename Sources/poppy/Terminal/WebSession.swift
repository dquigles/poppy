import AppKit
import WebKit

/// A website in the panel instead of a terminal (DESIGN §9.18). It is a session like any
/// other (sidebar row, dragging between pills, the saved layout) whose `command` is
/// `poppy-web <url>`, so the layout stores its page without a new field. The terminal
/// parts it inherits stay idle: no process, no status hooks, no usage.
final class WebSession: TerminalSession {
    private let page: WebPageView
    /// The page's URL or title changed (PanelController renames the row and saves the layout).
    var onNavigate: (() -> Void)?

    init(config: Config) {
        page = WebPageView(url: WebAddress.url(fromCommand: config.command))
        super.init(config: config)
        page.onNavigate = { [weak self] in self?.onNavigate?() }
    }

    override var command: String { WebAddress.command(for: page.url) }
    override var focusView: NSView? { page.focusTarget }
    override var isShown: Bool { page.superview != nil }
    override var screenText: String { page.url?.absoluteString ?? "" }
    override var agentPid: pid_t? { nil }

    /// The row's default name: the site's host, without "www.".
    var siteName: String { WebAddress.siteName(page.url) }

    override func attach(to host: NSView) {
        page.frame = host.bounds
        page.autoresizingMask = [.width, .height]
        host.addSubview(page)
    }

    override func detach() {
        page.removeFromSuperview()
    }

    /// Restart is a reload; a page that never loaded focuses the address field.
    override func restart() {
        appLog("web: reload")
        page.reload()
        onViewReplaced?()
    }

    override func terminateChild(reap: Bool = false) {
        page.stop()
    }

    /// Send Selection and drops on the pill paste into agents; a page has no prompt for them.
    override func paste(_ text: String) {
        appLog("web: paste into a web session is not supported")
    }

    override func pressReturn() {}
    override func pressKey(_ name: String) -> Bool { false }
    override func setLook(from settings: Config) {}
    override func appearanceChanged() {}
    override func switchTo(command: String, directory: String) {
        appLog("web: agent and folder changes don't apply to a web session")
    }

    /// ⌘+ / ⌘– / ⌘0 zoom the page while a web session is selected.
    func zoom(_ step: Int) {
        page.zoom(step)
    }
}

/// Parsing what's typed in the address field, and the `poppy-web` command (DESIGN §9.18).
nonisolated enum WebAddress {
    static let commandName = "poppy-web"
    static let searchURL = "https://duckduckgo.com/?q="

    static func command(for url: URL?) -> String {
        guard let url, url.scheme == "https" || url.scheme == "http" else { return commandName }
        return "\(commandName) \(url.absoluteString)"
    }

    /// The URL after `poppy-web`, if any.
    static func url(fromCommand command: String) -> URL? {
        let words = command.split(whereSeparator: \.isWhitespace)
        guard words.count >= 2, words[0] == commandName else { return nil }
        return URL(string: String(words[1]))
    }

    /// A URL as typed ("claude.ai", "http://localhost:3000"), else a search for the text.
    static func url(fromTyped typed: String) -> URL? {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if let url = URL(string: text), let scheme = url.scheme?.lowercased(),
           scheme == "http" || scheme == "https", url.host != nil {
            return url
        }
        let looksLikeHost = !text.contains(" ")
            && (text.contains(".") || text.hasPrefix("localhost"))
        if looksLikeHost, let url = URL(string: "https://" + text), url.host != nil {
            if url.host == "localhost" || url.host == "127.0.0.1" {
                return URL(string: "http://" + text)
            }
            return url
        }
        let query = text.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed.subtracting(["&", "+", "=", "?"])) ?? text
        return URL(string: searchURL + query)
    }

    static func siteName(_ url: URL?) -> String {
        guard let host = url?.host, !host.isEmpty else { return "Web" }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}

/// The address bar (back, forward, reload, address) over a WKWebView.
final class WebPageView: NSView, WKNavigationDelegate, WKUIDelegate, NSTextFieldDelegate {
    static let barHeight: CGFloat = 34

    private let webView: WKWebView
    private let address = NSTextField()
    private let back = WebPageView.button("chevron.left", "Back")
    private let forward = WebPageView.button("chevron.right", "Forward")
    private let reloadButton = WebPageView.button("arrow.clockwise", "Reload")
    private var observations: [NSKeyValueObservation] = []
    var onNavigate: (() -> Void)?

    var url: URL? { webView.url ?? initialURL }
    private var initialURL: URL?

    /// The page, or the address field while nothing has loaded.
    var focusTarget: NSView { url == nil ? address : webView }

    init(url: URL?) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()  // logins persist; one store for all web sessions
        webView = WKWebView(frame: .zero, configuration: configuration)
        initialURL = url
        super.init(frame: .zero)

        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsMagnification = true
        webView.underPageBackgroundColor = .clear

        address.placeholderString = "Search or enter a website"
        address.bezelStyle = .roundedBezel
        address.font = .systemFont(ofSize: 12)
        address.lineBreakMode = .byTruncatingTail
        address.cell?.isScrollable = true
        address.target = self
        address.action = #selector(addressEntered)
        address.delegate = self
        back.target = self
        back.action = #selector(goBack)
        forward.target = self
        forward.action = #selector(goForward)
        reloadButton.target = self
        reloadButton.action = #selector(reloadClicked)

        let bar = NSStackView(views: [back, forward, reloadButton, address])
        bar.orientation = .horizontal
        bar.spacing = 4
        bar.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 8)
        bar.translatesAutoresizingMaskIntoConstraints = false
        webView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(bar)
        addSubview(webView)
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: topAnchor),
            bar.leadingAnchor.constraint(equalTo: leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: trailingAnchor),
            bar.heightAnchor.constraint(equalToConstant: Self.barHeight),
            webView.topAnchor.constraint(equalTo: bar.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        // KVO catches in-page navigation (pushState) that the navigation delegate doesn't see.
        observations = [
            webView.observe(\.url) { [weak self] _, _ in MainActor.assumeIsolated { self?.navigated() } },
            webView.observe(\.canGoBack) { [weak self] _, _ in MainActor.assumeIsolated { self?.updateButtons() } },
            webView.observe(\.canGoForward) { [weak self] _, _ in MainActor.assumeIsolated { self?.updateButtons() } },
        ]
        updateButtons()
        if let url {
            address.stringValue = url.absoluteString
            webView.load(URLRequest(url: url))
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private static func button(_ symbol: String, _ label: String) -> NSButton {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: label) ?? NSImage()
        let button = NSButton(image: image, target: nil, action: nil)
        button.bezelStyle = .accessoryBarAction
        button.isBordered = false
        button.toolTip = label
        button.setContentHuggingPriority(.required, for: .horizontal)
        return button
    }

    func load(_ url: URL) {
        initialURL = url
        address.stringValue = url.absoluteString
        webView.load(URLRequest(url: url))
        window?.makeFirstResponder(webView)
    }

    func reload() {
        if webView.url != nil {
            webView.reload()
        } else if let initialURL {
            webView.load(URLRequest(url: initialURL))
        }
    }

    func stop() {
        webView.stopLoading()
    }

    /// ⌘+ (1), ⌘– (-1), ⌘0 (0, reset).
    func zoom(_ step: Int) {
        webView.pageZoom = step == 0 ? 1 : min(3, max(0.5, webView.pageZoom + CGFloat(step) * 0.1))
    }

    private func navigated() {
        if window?.firstResponder !== address.currentEditor() {
            address.stringValue = webView.url?.absoluteString ?? address.stringValue
        }
        onNavigate?()
    }

    private func updateButtons() {
        back.isEnabled = webView.canGoBack
        forward.isEnabled = webView.canGoForward
    }

    @objc private func addressEntered() {
        guard let url = WebAddress.url(fromTyped: address.stringValue) else { return }
        appLog("web: open \(url.host ?? url.absoluteString)")
        load(url)
    }

    @objc private func goBack() { webView.goBack() }
    @objc private func goForward() { webView.goForward() }
    @objc private func reloadClicked() { reload() }

    /// ⌘L focuses the address, ⌘R reloads, ⌘[ / ⌘] go back and forward (the panel passes
    /// ⌘ keys it doesn't use down the view hierarchy, DESIGN §6.2).
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, superview != nil,
              event.modifierFlags.intersection([.command, .shift, .control, .option]) == [.command] else {
            return super.performKeyEquivalent(with: event)
        }
        switch event.charactersIgnoringModifiers {
        case "l":
            window?.makeFirstResponder(address)
            address.currentEditor()?.selectAll(nil)
        case "r": reload()
        case "[": webView.goBack()
        case "]": webView.goForward()
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    // MARK: WKNavigationDelegate

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        appLog("web: load failed: \(error.localizedDescription)")
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        appLog("web: load failed: \(error.localizedDescription)")
    }

    // MARK: WKUIDelegate

    /// A link that opens a new window goes to the default browser; a script's window.open
    /// (often a sign-in) loads here instead, as there are no tabs.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard let url = navigationAction.request.url else { return nil }
        if navigationAction.navigationType == .linkActivated {
            NSWorkspace.shared.open(url)
        } else {
            webView.load(navigationAction.request)
        }
        return nil
    }

    /// An <input type=file>: the open panel above the expanded panel, with Poppy active
    /// only while it shows (as the folder picker does, DESIGN §9.8).
    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor ([URL]?) -> Void) {
        let previous = NSWorkspace.shared.frontmostApplication
        let picker = NSOpenPanel()
        picker.canChooseFiles = true
        picker.canChooseDirectories = parameters.allowsDirectories
        picker.allowsMultipleSelection = parameters.allowsMultipleSelection
        picker.collectionBehavior.insert([.moveToActiveSpace, .fullScreenAuxiliary])
        picker.level = .statusBar + 1
        NSApp.activate()
        picker.begin { [weak self] response in
            MainActor.assumeIsolated {
                if let previous, previous != NSRunningApplication.current {
                    NSApp.yieldActivation(to: previous)
                    previous.activate()
                }
                completionHandler(response == .OK ? picker.urls : nil)
                if let self { self.window?.makeKeyAndOrderFront(nil); self.window?.makeFirstResponder(self.webView) }
            }
        }
    }
}
