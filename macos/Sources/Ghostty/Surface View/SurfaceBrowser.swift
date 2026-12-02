import SwiftUI
import WebKit

extension Ghostty {
    /// Turtle: the browser tabs of every terminal.
    ///
    /// A terminal has at most one tab. A program in it opens and drives the
    /// tab with `turtle-browser`, and the user sees it in the pane on the
    /// right of the window the terminal is in, where they can use it too,
    /// to sign in for example. Tabs keep their cookies in the app's own
    /// store, so a sign-in lasts until the site ends it.
    @MainActor
    final class BrowserStore: ObservableObject {
        static let shared = BrowserStore()

        @Published private(set) var browsers: [Browser] = []

        /// Goes up each time a tab is brought forward. The tab of a window
        /// with the highest number is the one the pane shows.
        private var clock = 0

        func browser(for surface: OSSurfaceView) -> Browser? {
            browsers.first { $0.surfaceID == surface.id }
        }

        /// The tabs to draw in the pane of the window with these terminals.
        func tabs(in surfaces: [SurfaceView]) -> [Browser] {
            let ids = Set(surfaces.map(\.id))
            return browsers.filter { $0.shown && ids.contains($0.surfaceID) }
        }

        /// Bring a tab forward, showing the pane if it was hidden.
        func activate(_ browser: Browser) {
            objectWillChange.send()
            clock += 1
            browser.activation = clock
            browser.shown = true
        }

        func close(_ browser: Browser) {
            browser.stop()
            browsers.removeAll { $0 === browser }
        }

        /// Hide the pane of the window with these terminals. The pages stay
        /// loaded.
        func hide(in surfaces: [SurfaceView]) {
            objectWillChange.send()
            let ids = Set(surfaces.map(\.id))
            for browser in browsers where ids.contains(browser.surfaceID) {
                browser.shown = false
            }
        }

        /// A terminal went away, and its tab goes with it.
        func remove(surfaceID: UUID) {
            for browser in browsers where browser.surfaceID == surfaceID {
                browser.stop()
            }
            browsers.removeAll { $0.surfaceID == surfaceID }
        }

        /// Whether the dashboard is in the pane. Unlike a browser tab it
        /// belongs to no terminal, so it is in the pane of every window,
        /// and is remembered when the app is quit.
        @Published private(set) var dashboardShown = UserDefaults.standard.bool(forKey: BrowserStore.dashboardKey) {
            didSet { UserDefaults.standard.set(dashboardShown, forKey: Self.dashboardKey) }
        }

        /// The dashboard's turn in `clock`, as `Browser.activation` is a
        /// tab's.
        private(set) var dashboardActivation = 0

        private static let dashboardKey = "TurtleDashboardShown"

        /// Whether the dashboard is what the pane with these tabs shows.
        func dashboardInFront(of tabs: [Browser]) -> Bool {
            guard dashboardShown else { return false }
            return tabs.allSatisfy { $0.activation < dashboardActivation }
        }

        func showDashboard() {
            objectWillChange.send()
            clock += 1
            dashboardActivation = clock
            dashboardShown = true
        }

        func hideDashboard() {
            dashboardShown = false
        }

        /// The key binding for the dashboard: bring it to the front of the
        /// pane, or put it away if it is there already.
        func toggleDashboard(for surface: SurfaceView) {
            let shown = tabs(in: Self.windowSurfaces(of: surface))
            if dashboardInFront(of: shown) {
                hideDashboard()
            } else {
                showDashboard()
            }
        }

        /// The key binding for the browser: show or hide the tabs of a
        /// terminal's window. With nothing to show, the terminal gets an
        /// empty tab to type an address into.
        func toggle(for surface: SurfaceView) {
            let surfaces = Self.windowSurfaces(of: surface)
            let shown = tabs(in: surfaces)
            if !shown.isEmpty {
                // Behind the dashboard, they come forward instead.
                if dashboardInFront(of: shown) {
                    activate(browser(for: surface).flatMap { $0.shown ? $0 : nil }
                        ?? shown.max { $0.activation < $1.activation } ?? shown[0])
                } else {
                    hide(in: surfaces)
                }
                return
            }

            let ids = Set(surfaces.map(\.id))
            let hidden = browsers.filter { ids.contains($0.surfaceID) }
            if hidden.isEmpty {
                activate(make(for: surface))
                return
            }
            for browser in hidden {
                browser.shown = true
            }
            activate(browser(for: surface) ?? hidden.max { $0.activation < $1.activation } ?? hidden[0])
        }

        private func make(for surface: SurfaceView) -> Browser {
            let browser = Browser(surface: surface)
            browsers.append(browser)
            return browser
        }

        private static func windowSurfaces(of surface: SurfaceView) -> [SurfaceView] {
            guard let controller = surface.window?.windowController as? BaseTerminalController else {
                return [surface]
            }
            let surfaces = Array(controller.surfaceTree)
            return surfaces.contains { $0 === surface } ? surfaces : surfaces + [surface]
        }

        // MARK: Requests

        /// A program in `surface` asked for something. The request is the
        /// JSON object in `<path>.req`, and the answer goes to `<path>.res`
        /// as `{"ok": bool, "text": string}`. An empty path is the key
        /// binding that shows or hides the pane.
        func request(path: String, from surface: SurfaceView) {
            guard !path.isEmpty else {
                toggle(for: surface)
                return
            }

            let source = URL(fileURLWithPath: path + ".req")
            guard let data = try? Data(contentsOf: source),
                  data.count <= 1 << 20,
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                Ghostty.logger.warning("browser request is missing or isn't JSON")
                return
            }

            Task { @MainActor in
                let response = await self.run(object, for: surface)
                let answer: [String: Any] = ["ok": response.ok, "text": response.text]
                guard let out = try? JSONSerialization.data(withJSONObject: answer) else { return }
                // Written beside and moved into place, so that the program
                // never reads half an answer.
                let partial = URL(fileURLWithPath: path + ".res.partial")
                let final = URL(fileURLWithPath: path + ".res")
                do {
                    try out.write(to: partial)
                    try FileManager.default.moveItem(at: partial, to: final)
                } catch {
                    Ghostty.logger.warning("couldn't answer a browser request: \(error.localizedDescription)")
                }
            }
        }

        /// Which tab a request is for: the terminal's own, or, if it has
        /// none or the request asks for it (`shown`), the tab the pane of
        /// its window is showing. That one may be another terminal's, or
        /// one the user opened by hand, and is what they mean by "the
        /// page I'm on".
        private func run(_ request: [String: Any], for surface: SurfaceView) async -> Browser.Response {
            let command = request["cmd"] as? String ?? ""
            let own = browser(for: surface)
            let showing = tabs(in: Self.windowSurfaces(of: surface)).max { $0.activation < $1.activation }
            let wantsShown = request["shown"] as? Bool == true
            let target = wantsShown ? showing : (own ?? showing)

            let response: Browser.Response
            switch command {
            case "open":
                if wantsShown {
                    guard let showing else { return .noTab }
                    response = await showing.open(request)
                    break
                }
                let browser = own ?? make(for: surface)
                // A new tab comes forward. One that is already up is left
                // where it is, since the user may be busy in another.
                if own == nil || !browser.shown {
                    activate(browser)
                }
                return await browser.open(request)

            case "show":
                guard let target else { return .noTab }
                activate(target)
                return .ok(target.statusLine)

            case "hide":
                hide(in: Self.windowSurfaces(of: surface))
                return .ok("hidden")

            case "close":
                guard let closing = wantsShown ? showing : own else { return .ok("no tab was open") }
                close(closing)
                return .ok("closed")

            default:
                guard let target else { return .noTab }
                response = await target.run(command, request)
            }

            // Say whose tab that was, when it isn't plainly the terminal's
            // own tab in front.
            guard response.ok, let target else { return response }
            if target.surfaceID != surface.id {
                return .ok(response.text +
                    "\nnote: this is the tab the pane is showing. Another terminal or the user opened it.")
            }
            if let showing, showing !== target {
                return .ok(response.text +
                    "\nnote: the pane is showing a different tab: \(showing.statusLine.dropFirst(6)). " +
                    "Add --shown to a command to work with that one.")
            }
            return response
        }
    }

    /// Turtle: one browser tab, which belongs to a terminal.
    @MainActor
    final class Browser: NSObject, ObservableObject, Identifiable {
        let id = UUID()
        let surfaceID: UUID
        let webView: WKWebView

        @Published private(set) var title = ""
        @Published private(set) var address = ""
        @Published private(set) var isLoading = false
        @Published private(set) var canGoBack = false
        @Published private(set) var canGoForward = false

        /// A short line under the toolbar, such as where a download went.
        @Published var notice: String?

        /// Whether the tab is in its window's pane. See `BrowserStore`.
        fileprivate(set) var shown = true
        fileprivate(set) var activation = 0

        /// Why the last page didn't load, if it didn't.
        private var loadError: String?

        /// Files downloaded since the last answer to the program.
        private var downloads: [URL] = []
        private var downloadTargets: [ObjectIdentifier: URL] = [:]

        /// The message of the dialog the page is showing, if any.
        private var dialog: String?

        private var observations: [NSKeyValueObservation] = []

        struct Response {
            let ok: Bool
            let text: String

            static func ok(_ text: String) -> Response { .init(ok: true, text: text) }
            static func error(_ text: String) -> Response { .init(ok: false, text: text) }

            static let noTab = Response.error(
                "The browser pane has no tab for this terminal, and shows none. " +
                "Open a page first: turtle-browser open <url>")
        }

        init(surface: OSSurfaceView) {
            surfaceID = surface.id

            let configuration = WKWebViewConfiguration()
            // The app's own persistent store: sign-ins survive a restart.
            configuration.websiteDataStore = .default()
            // What Safari adds to WebKit's user agent. Without it some
            // sites turn an embedded browser away.
            configuration.applicationNameForUserAgent = "Version/18.5 Safari/605.1.15"

            // A size to lay pages out at while the pane is hidden.
            webView = WKWebView(
                frame: NSRect(x: 0, y: 0, width: 1100, height: 800),
                configuration: configuration)
            webView.allowsBackForwardNavigationGestures = true
            webView.allowsMagnification = true
            if #available(macOS 13.3, *) {
                webView.isInspectable = true
            }

            super.init()

            webView.navigationDelegate = self
            webView.uiDelegate = self

            let sync: (WKWebView) -> Void = { [weak self] _ in
                Task { @MainActor in self?.sync() }
            }
            observations = [
                webView.observe(\.title) { view, _ in sync(view) },
                webView.observe(\.url) { view, _ in sync(view) },
                webView.observe(\.isLoading) { view, _ in sync(view) },
                webView.observe(\.canGoBack) { view, _ in sync(view) },
                webView.observe(\.canGoForward) { view, _ in sync(view) },
            ]
        }

        private func sync() {
            title = webView.title ?? ""
            address = webView.url?.absoluteString ?? ""
            isLoading = webView.isLoading
            canGoBack = webView.canGoBack
            canGoForward = webView.canGoForward
        }

        fileprivate func stop() {
            observations.removeAll()
            webView.stopLoading()
            webView.removeFromSuperview()
        }

        // MARK: Navigation

        /// Turn text into a URL to load: an address as it is, and a host
        /// name with `https://` put before it. Anything else is a web
        /// search if `search` is set, as for the address field. It is not
        /// for a program, whose text shouldn't go to a search engine
        /// because it didn't look like an address.
        static func url(from text: String, search: Bool) -> URL? {
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }

            if let url = URL(string: text), let scheme = url.scheme?.lowercased(),
               ["http", "https"].contains(scheme), url.host != nil {
                return url
            }
            if text == "about:blank" {
                return URL(string: text)
            }

            let hostLike = !text.contains(" ") &&
                (text.contains(".") || text.hasPrefix("localhost") || text.contains(":")) &&
                !text.contains("://")
            if hostLike {
                // A local server rarely has a certificate.
                let local = text.hasPrefix("localhost") || text.hasPrefix("127.0.0.1") || text.hasPrefix("[::1]")
                if let url = URL(string: (local ? "http://" : "https://") + text), url.host != nil {
                    return url
                }
            }

            guard search else { return nil }
            var query = URLComponents(string: "https://www.google.com/search")
            query?.queryItems = [URLQueryItem(name: "q", value: text)]
            return query?.url
        }

        /// Load what the user typed in the address field.
        func navigate(to text: String) {
            guard let url = Self.url(from: text, search: true) else { return }
            loadError = nil
            webView.load(URLRequest(url: url))
        }

        func goBack() { webView.goBack() }
        func goForward() { webView.goForward() }

        func reload() {
            if webView.url == nil { return }
            webView.reload()
        }

        func stopLoading() { webView.stopLoading() }

        func openInDefaultBrowser() {
            guard let url = webView.url, ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
            NSWorkspace.shared.open(url)
        }

        // MARK: Requests

        /// One line about where the tab is, which ends most answers.
        var statusLine: String {
            let url = webView.url?.absoluteString ?? "about:blank"
            var line = "page: \(url)"
            if let title = webView.title, !title.isEmpty {
                line += " \"\(title)\""
            }
            if webView.isLoading {
                line += " (still loading)"
            }
            return line
        }

        /// Wait for a page load that an action may have started.
        private func settle(timeout: TimeInterval = 12) async {
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard webView.isLoading else { return }
            let deadline = Date().addingTimeInterval(timeout)
            while webView.isLoading && Date() < deadline {
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            // Give the page's own scripts a moment to draw.
            try? await Task.sleep(nanoseconds: 250_000_000)
        }

        /// What to tell the program besides the answer to its request:
        /// where the tab is now, and anything that happened meanwhile.
        ///
        /// `page` is false after something that left the tab on the page
        /// it was on, which the program has been told about already.
        private func trailer(page: Bool = true) async -> String {
            var lines = [statusLine]
            if let dialog {
                lines.append("note: the page is showing a dialog that waits for the user: \(dialog)")
            }
            for url in downloads {
                lines.append("downloaded: \(url.path)")
            }
            downloads.removeAll()
            if page, let asks = try? await script("return T.asksForSecret();") as? Bool, asks {
                lines.append(
                    "note: this page asks for a password or a code. Ask the user to " +
                    "enter it in the browser pane and to say when they are done.")
            }
            return lines.joined(separator: "\n")
        }

        fileprivate func open(_ request: [String: Any]) async -> Response {
            let text = request["url"] as? String ?? ""
            guard !text.isEmpty else {
                return .ok(await trailer())
            }
            guard let url = Self.url(from: text, search: false) else {
                return .error(
                    "That isn't a web address: \(text)\n" +
                    "This browser opens http and https pages. To search, open a search engine's address.")
            }

            loadError = nil
            webView.load(URLRequest(url: url))
            await settle(timeout: request["timeout"] as? Double ?? 20)
            if let loadError {
                return .error("Couldn't load \(url.absoluteString): \(loadError)")
            }
            return .ok(await trailer())
        }

        fileprivate func run(_ command: String, _ request: [String: Any]) async -> Response {
            let before = webView.url
            do {
                switch command {
                case "status":
                    return .ok(await trailer())

                case "back", "forward", "reload":
                    if command == "back" {
                        guard webView.canGoBack else { return .error("There is no page to go back to.") }
                        webView.goBack()
                    } else if command == "forward" {
                        guard webView.canGoForward else { return .error("There is no page to go forward to.") }
                        webView.goForward()
                    } else {
                        webView.reload()
                    }
                    await settle()
                    return .ok(await trailer())

                case "text":
                    let text = try await script(
                        "return T.text(max, offset);",
                        arguments: [
                            "max": request["max"] as? Int ?? 20000,
                            "offset": request["offset"] as? Int ?? 0,
                        ]) as? String ?? ""
                    return .ok(text + "\n\n" + (await trailer(page: false)))

                case "elements":
                    let text = try await script(
                        "return T.snapshot(filter, limit);",
                        arguments: [
                            "filter": request["filter"] as? String ?? "",
                            "limit": request["limit"] as? Int ?? 150,
                        ]) as? String ?? ""
                    return .ok(text + "\n\n" + (await trailer(page: false)))

                case "click":
                    let done = try await script(
                        "return T.click(target, byText);",
                        arguments: targetArguments(request)) as? String ?? ""
                    await settle()
                    return .ok(done + "\n" + (await trailer(page: webView.url != before)))

                case "type":
                    var arguments = targetArguments(request)
                    arguments["text"] = request["text"] as? String ?? ""
                    arguments["append"] = request["append"] as? Bool ?? false
                    var done = try await script(
                        "return T.type(target, byText, text, append);",
                        arguments: arguments) as? String ?? ""
                    if request["enter"] as? Bool == true {
                        done += "\n" + (try await script("return T.key('Enter', '', false);") as? String ?? "")
                    }
                    await settle()
                    return .ok(done + "\n" + (await trailer(page: webView.url != before)))

                case "select":
                    var arguments = targetArguments(request)
                    arguments["option"] = request["option"] as? String ?? ""
                    let done = try await script(
                        "return T.select(target, byText, option);",
                        arguments: arguments) as? String ?? ""
                    await settle()
                    return .ok(done + "\n" + (await trailer(page: webView.url != before)))

                case "key":
                    var arguments = targetArguments(request)
                    arguments["key"] = request["key"] as? String ?? ""
                    let done = try await script(
                        "return T.key(key, target, byText);",
                        arguments: arguments) as? String ?? ""
                    await settle()
                    return .ok(done + "\n" + (await trailer(page: webView.url != before)))

                case "scroll":
                    let done = try await script(
                        "return T.scroll(to);",
                        arguments: ["to": request["to"] as? String ?? "down"]) as? String ?? ""
                    return .ok(done)

                case "wait":
                    return await wait(request)

                case "eval":
                    return .ok(try await evaluate(request["js"] as? String ?? ""))

                case "screenshot":
                    return try await screenshot(request)

                default:
                    return .error("turtle-browser doesn't know the command '\(command)'.")
                }
            } catch {
                return .error(Self.describe(error))
            }
        }

        private func targetArguments(_ request: [String: Any]) -> [String: Any] {
            [
                "target": request["target"] as? String ?? "",
                "byText": request["by_text"] as? Bool ?? false,
            ]
        }

        /// Wait until the page has some text, or for a number of seconds.
        private func wait(_ request: [String: Any]) async -> Response {
            let timeout = min(request["timeout"] as? Double ?? 15, 120)
            guard let wanted = request["text"] as? String, !wanted.isEmpty else {
                try? await Task.sleep(nanoseconds: UInt64(min(timeout, 30) * 1_000_000_000))
                return .ok(await trailer())
            }

            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                let found = try? await script(
                    "return T.hasText(wanted);",
                    arguments: ["wanted": wanted]) as? Bool
                if found == true {
                    return .ok("found \"\(wanted)\"\n" + (await trailer(page: false)))
                }
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
            return .error(
                "\"\(wanted)\" didn't appear within \(Int(timeout)) seconds.\n" + (await trailer(page: false)))
        }

        /// Run the program's own script in the page and print what it
        /// gives back. It may be an expression or a function body.
        private func evaluate(_ code: String) async throws -> String {
            guard !code.isEmpty else { return "" }
            let format = "return T.format(value);"
            do {
                let body = "const value = await (async () => { return (\n\(code)\n); })(); " + format
                return try await script(body) as? String ?? ""
            } catch {
                guard Self.describe(error).hasPrefix("SyntaxError") else { throw error }
                // Not an expression, so it is statements with their own return.
                let body = "const value = await (async () => {\n\(code)\n})(); " + format
                return try await script(body) as? String ?? ""
            }
        }

        private func screenshot(_ request: [String: Any]) async throws -> Response {
            let configuration = WKSnapshotConfiguration()
            // One pixel per point is plenty to read a page by.
            configuration.snapshotWidth = NSNumber(value: Double(webView.bounds.width))

            let image: NSImage = try await withCheckedThrowingContinuation { continuation in
                webView.takeSnapshot(with: configuration) { image, error in
                    if let image {
                        continuation.resume(returning: image)
                    } else {
                        continuation.resume(throwing: error ?? CocoaError(.featureUnsupported))
                    }
                }
            }
            guard let tiff = image.tiffRepresentation,
                  let bitmap = NSBitmapImageRep(data: tiff),
                  let png = bitmap.representation(using: .png, properties: [:]) else {
                return .error("Couldn't make a picture of the page.")
            }

            let url: URL
            if let path = request["path"] as? String, !path.isEmpty {
                url = URL(fileURLWithPath: path)
            } else {
                let directory = FileManager.default.temporaryDirectory
                    .appendingPathComponent("turtle-browser", isDirectory: true)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let stamp = Int(Date().timeIntervalSince1970 * 1000)
                url = directory.appendingPathComponent("page-\(stamp).png")
            }
            try png.write(to: url)
            return .ok(url.path + "\n" + statusLine)
        }

        /// Run a script in the page with the helpers of `library` as `T`.
        private func script(_ body: String, arguments: [String: Any] = [:]) async throws -> Any? {
            try await withCheckedThrowingContinuation { continuation in
                webView.callAsyncJavaScript(
                    Self.library + "\n" + body,
                    arguments: arguments,
                    in: nil,
                    in: .page
                ) { result in
                    switch result {
                    case .success(let value):
                        continuation.resume(returning: value is NSNull ? nil : value)
                    case .failure(let error):
                        continuation.resume(throwing: error)
                    }
                }
            }
        }

        /// The message of a script's exception, or of any other error.
        private static func describe(_ error: Swift.Error) -> String {
            let info = (error as NSError).userInfo
            if let message = info["WKJavaScriptExceptionMessage"] as? String {
                // Ours come as `Error: <what to tell the program>`.
                return message.hasPrefix("Error: ") ? String(message.dropFirst(7)) : message
            }
            return error.localizedDescription
        }
    }
}

// MARK: Page delegates

extension Ghostty.Browser: WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    func webView(
        _ webView: WKWebView,
        decidePolicyFor action: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        if action.shouldPerformDownload {
            decisionHandler(.download)
            return
        }

        // Pages on the web and what they make themselves. Links into other
        // apps, such as mailto, go nowhere.
        let scheme = action.request.url?.scheme?.lowercased() ?? ""
        let allowed = ["http", "https", "about", "blob", "data"].contains(scheme)
        decisionHandler(allowed ? .allow : .cancel)
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor response: WKNavigationResponse,
        decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
    ) {
        decisionHandler(response.canShowMIMEType ? .allow : .download)
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        loadError = nil
    }

    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: Swift.Error
    ) {
        failed(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Swift.Error) {
        failed(error)
    }

    private func failed(_ error: Swift.Error) {
        let error = error as NSError
        // A load that was replaced by another, or became a download.
        if error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled { return }
        if error.domain == "WebKitErrorDomain" && error.code == 102 { return }
        loadError = error.localizedDescription
        notice = error.localizedDescription
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        webView.reload()
    }

    /// A link that asks for a new window opens in this tab.
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for action: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if action.targetFrame == nil {
            webView.load(action.request)
        }
        return nil
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping () -> Void
    ) {
        present(message: message, cancel: false, field: nil) { _, _ in completionHandler() }
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (Bool) -> Void
    ) {
        present(message: message, cancel: true, field: nil) { accepted, _ in completionHandler(accepted) }
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptTextInputPanelWithPrompt prompt: String,
        defaultText: String?,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (String?) -> Void
    ) {
        present(message: prompt, cancel: true, field: defaultText ?? "") { accepted, text in
            completionHandler(accepted ? text : nil)
        }
    }

    /// Show a dialog a page asked for, as a sheet on the window. The page
    /// waits for the answer, which is the user's to give. With no window
    /// to show it on, the dialog is turned down.
    private func present(
        message: String,
        cancel: Bool,
        field: String?,
        completion: @escaping (Bool, String) -> Void
    ) {
        guard let window = webView.window else {
            completion(false, "")
            return
        }

        let alert = NSAlert()
        alert.messageText = webView.url?.host ?? "This page"
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        if cancel {
            alert.addButton(withTitle: "Cancel")
        }
        var input: NSTextField?
        if let field {
            let text = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
            text.stringValue = field
            alert.accessoryView = text
            input = text
        }

        dialog = message
        alert.beginSheetModal(for: window) { [weak self] response in
            self?.dialog = nil
            completion(response == .alertFirstButtonReturn, input?.stringValue ?? "")
        }
    }

    /// A page's file field. The user picks the files.
    func webView(
        _ webView: WKWebView,
        runOpenPanelWith parameters: WKOpenPanelParameters,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping ([URL]?) -> Void
    ) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories
        panel.begin { response in
            completionHandler(response == .OK ? panel.urls : nil)
        }
    }

    // MARK: Downloads

    func download(
        _ download: WKDownload,
        decideDestinationUsing response: URLResponse,
        suggestedFilename: String,
        completionHandler: @escaping (URL?) -> Void
    ) {
        let folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory

        // Only the last part of the name: it comes from the site.
        var name = URL(fileURLWithPath: suggestedFilename).lastPathComponent
        if name.isEmpty || name == "." || name == ".." || name == "/" {
            name = "download"
        }

        // Never write over a file that is already there.
        let stem = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var target = folder.appendingPathComponent(name)
        var count = 1
        while FileManager.default.fileExists(atPath: target.path) {
            count += 1
            let numbered = ext.isEmpty ? "\(stem) \(count)" : "\(stem) \(count).\(ext)"
            target = folder.appendingPathComponent(numbered)
        }

        downloadTargets[ObjectIdentifier(download)] = target
        completionHandler(target)
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let target = downloadTargets.removeValue(forKey: ObjectIdentifier(download)) else { return }
        downloads.append(target)
        notice = "Downloaded \(target.lastPathComponent) to Downloads"
    }

    func download(_ download: WKDownload, didFailWithError error: Swift.Error, resumeData: Data?) {
        downloadTargets.removeValue(forKey: ObjectIdentifier(download))
        notice = "Download failed: \(error.localizedDescription)"
    }
}

// MARK: The pane

extension Ghostty {
    /// Turtle: the browser pane on the right of a window. It is empty, and
    /// takes no room, until a terminal of the window has a tab to show.
    struct BrowserPaneView: View {
        /// The terminals of the window.
        let surfaces: [SurfaceView]

        /// The terminal's background color, which the pane's bars share.
        let background: Color

        @ObservedObject private var store = BrowserStore.shared

        /// The width the user dragged the pane to. Zero until they do.
        @AppStorage("TurtleBrowserPaneWidth") private var storedWidth: Double = 0
        @AppStorage("TurtleDashboardPaneWidth") private var storedDashboardWidth: Double = 0
        @State private var dragStartWidth: CGFloat?

        private static let minWidth: CGFloat = 320
        private static let minDashboardWidth: CGFloat = 260
        private static let minTerminalWidth: CGFloat = 280

        var body: some View {
            let tabs = store.tabs(in: surfaces)
            let current = tabs.max(by: { $0.activation < $1.activation })
            let dashboard = store.dashboardInFront(of: tabs)
            if store.dashboardShown || current != nil {
                let width = paneWidth(wide: !tabs.isEmpty)
                HStack(spacing: 0) {
                    resizeHandle(width: width, wide: !tabs.isEmpty)

                    VStack(spacing: 0) {
                        if tabs.count + (store.dashboardShown ? 1 : 0) > 1 {
                            tabStrip(tabs, current: dashboard ? nil : current)
                            Divider()
                        }
                        if dashboard {
                            DashboardView(onHide: { store.hideDashboard() })
                        } else if let current {
                            BrowserToolbar(browser: current) {
                                store.hide(in: surfaces)
                            }
                            .id(current.id)
                            Divider()
                            BrowserPage(browser: current)
                                .id(current.id)
                        }
                    }
                }
                .frame(width: width)
                .background(background)
            }
        }

        private var windowWidth: CGFloat {
            surfaces.first?.window?.contentLayoutRect.width ?? 1200
        }

        /// A pane with a page in it is wide. With only the dashboard it is
        /// a narrow column, and each keeps the width it was dragged to.
        private func paneWidth(wide: Bool) -> CGFloat {
            let least = wide ? Self.minWidth : Self.minDashboardWidth
            let most = max(windowWidth - Self.minTerminalWidth, least)
            let stored = wide ? storedWidth : storedDashboardWidth
            let wanted = stored > 0 ? CGFloat(stored) : (wide ? windowWidth * 0.45 : 340)
            return min(max(wanted, least), most)
        }

        private func tabStrip(_ tabs: [Browser], current: Browser?) -> some View {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    if store.dashboardShown {
                        PaneTab(
                            label: "Usage",
                            selected: current == nil,
                            onSelect: { store.showDashboard() },
                            onClose: { store.hideDashboard() })
                    }
                    ForEach(tabs) { tab in
                        BrowserTab(
                            browser: tab,
                            selected: tab === current,
                            onSelect: { store.activate(tab) },
                            onClose: { store.close(tab) })
                    }
                }
                .padding(.horizontal, 6)
            }
            .frame(height: 26)
        }

        /// The left edge of the pane, which drags to resize it.
        private func resizeHandle(width: CGFloat, wide: Bool) -> some View {
            Rectangle()
                .fill(Color(NSColor.separatorColor))
                .frame(width: 1)
                .padding(.horizontal, 2)
                .contentShape(Rectangle())
                .onHover { inside in
                    if inside {
                        NSCursor.resizeLeftRight.push()
                    } else {
                        NSCursor.pop()
                    }
                }
                .gesture(
                    DragGesture(minimumDistance: 1, coordinateSpace: .global)
                        .onChanged { drag in
                            let start = dragStartWidth ?? width
                            dragStartWidth = start
                            let dragged = Double(start - drag.translation.width)
                            if wide {
                                storedWidth = dragged
                            } else {
                                storedDashboardWidth = dragged
                            }
                        }
                        .onEnded { _ in
                            dragStartWidth = nil
                            let settled = Double(paneWidth(wide: wide))
                            if wide {
                                storedWidth = settled
                            } else {
                                storedDashboardWidth = settled
                            }
                        }
                )
        }
    }

    /// One tab of the strip at the top of the pane, shown when the pane
    /// has more than one thing in it.
    private struct PaneTab: View {
        let label: String
        let selected: Bool
        let onSelect: () -> Void
        let onClose: () -> Void

        var body: some View {
            HStack(spacing: 4) {
                Text(label)
                    .font(.system(size: 11, weight: selected ? .medium : .regular))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 140, alignment: .leading)

                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .bold))
                        .frame(width: 14, height: 14)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Close tab")
                .accessibilityLabel("Close tab")
            }
            .padding(.horizontal, 8)
            .frame(height: 20)
            .background(
                RoundedRectangle(cornerRadius: 5)
                    .fill(Color.primary.opacity(selected ? 0.12 : 0))
            )
            .foregroundStyle(selected ? .primary : .secondary)
            .contentShape(Rectangle())
            .onTapGesture(perform: onSelect)
        }
    }

    /// The tab of a browser, named after its page.
    private struct BrowserTab: View {
        @ObservedObject var browser: Browser
        let selected: Bool
        let onSelect: () -> Void
        let onClose: () -> Void

        var body: some View {
            PaneTab(label: label, selected: selected, onSelect: onSelect, onClose: onClose)
        }

        private var label: String {
            if !browser.title.isEmpty { return browser.title }
            if let host = URL(string: browser.address)?.host { return host }
            return "New tab"
        }
    }

    /// Back, forward, reload, the address and the buttons of the pane.
    private struct BrowserToolbar: View {
        @ObservedObject var browser: Browser
        let onHide: () -> Void

        @State private var draft = ""
        @FocusState private var editing: Bool

        var body: some View {
            VStack(spacing: 0) {
                HStack(spacing: 4) {
                    button("chevron.left", help: "Back") { browser.goBack() }
                        .disabled(!browser.canGoBack)
                    button("chevron.right", help: "Forward") { browser.goForward() }
                        .disabled(!browser.canGoForward)
                    if browser.isLoading {
                        button("xmark", help: "Stop") { browser.stopLoading() }
                    } else {
                        button("arrow.clockwise", help: "Reload") { browser.reload() }
                    }

                    TextField("Type a URL", text: $draft)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .focused($editing)
                        .padding(.horizontal, 8)
                        .frame(height: 22)
                        .background(
                            RoundedRectangle(cornerRadius: 6)
                                .fill(Color.primary.opacity(0.08))
                        )
                        .onSubmit {
                            browser.navigate(to: draft)
                            editing = false
                        }
                        .accessibilityLabel("Address")

                    button("safari", help: "Open in your browser") { browser.openInDefaultBrowser() }
                    button("sidebar.right", help: "Hide the browser", action: onHide)
                }
                .padding(.horizontal, 6)
                .frame(height: 30)

                if let notice = browser.notice {
                    HStack(spacing: 6) {
                        Text(notice)
                            .font(.system(size: 11))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 4)
                        button("xmark", help: "Dismiss") { browser.notice = nil }
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 22)
                    .foregroundStyle(.secondary)
                }
            }
            .onAppear { draft = browser.address }
            .onChange(of: browser.address) { address in
                // Not while the user is typing an address of their own.
                if !editing {
                    draft = address
                }
            }
            .onChange(of: editing) { editing in
                if !editing {
                    draft = browser.address
                }
            }
        }

        private func button(
            _ symbol: String,
            help: String,
            action: @escaping () -> Void
        ) -> some View {
            Button(action: action) {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help(help)
            .accessibilityLabel(help)
        }
    }

    /// The page of a tab, or a hint while it has none.
    private struct BrowserPage: View {
        @ObservedObject var browser: Browser

        var body: some View {
            ZStack {
                BrowserWebView(browser: browser)

                if browser.address.isEmpty && !browser.isLoading {
                    VStack(spacing: 8) {
                        Image(systemName: "globe")
                            .font(.system(size: 28))
                        Text("Type a URL, or ask Claude to open a site.")
                            .font(.system(size: 12))
                    }
                    .foregroundStyle(.secondary)
                    .allowsHitTesting(false)
                }
            }
        }
    }

    /// Puts a tab's web view in the pane. The web view belongs to the
    /// tab and outlives this view, so the page stays as it is while the
    /// pane is hidden or shows another tab.
    private struct BrowserWebView: NSViewRepresentable {
        let browser: Browser

        func makeNSView(context: Context) -> NSView {
            let container = NSView()
            attach(to: container)
            return container
        }

        func updateNSView(_ container: NSView, context: Context) {
            attach(to: container)
        }

        private func attach(to container: NSView) {
            let web = browser.webView
            guard web.superview !== container else { return }
            for view in container.subviews {
                view.removeFromSuperview()
            }
            web.frame = container.bounds
            web.autoresizingMask = [.width, .height]
            container.addSubview(web)
        }
    }
}

// MARK: Page helpers

extension Ghostty.Browser {
    /// What every script run for a program starts with: `T`, the helpers
    /// that find, describe and operate the page's controls.
    ///
    /// A control is known to the program by its number in the last list
    /// it was given, kept in `window.__turtleControls`. Fields for
    /// passwords, one-time codes and card details are listed without
    /// their content and can't be typed into: those are the user's to
    /// fill in.
    static let library = #"""
    const T = (() => {
      const SELECTOR = [
        'a[href]', 'button', 'input:not([type=hidden])', 'select', 'textarea', 'summary',
        '[role=button]', '[role=link]', '[role=tab]', '[role=menuitem]',
        '[role=menuitemcheckbox]', '[role=menuitemradio]', '[role=checkbox]', '[role=radio]',
        '[role=switch]', '[role=option]', '[role=combobox]', '[role=textbox]',
        '[role=searchbox]', '[contenteditable=""]', '[contenteditable=true]', '[onclick]',
      ].join(',');

      const clean = (text, most) => {
        const s = String(text || '').replace(/\s+/g, ' ').trim();
        return s.length > most ? s.slice(0, most - 1) + '…' : s;
      };
      const view = (el) => el.ownerDocument.defaultView || window;
      const isBox = (el) => el.tagName === 'INPUT' && (el.type === 'checkbox' || el.type === 'radio');

      const shown = (el) => {
        const r = el.getBoundingClientRect();
        if (r.width < 1 || r.height < 1) return false;
        const s = view(el).getComputedStyle(el);
        return s.visibility !== 'hidden' && s.display !== 'none';
      };

      const walk = (root, out) => {
        for (const el of root.querySelectorAll('*')) {
          if (out.length >= 3000) return;
          if (el.matches(SELECTOR)) out.push(el);
          if (el.shadowRoot) walk(el.shadowRoot, out);
          if (el.tagName === 'IFRAME') {
            try { if (el.contentDocument) walk(el.contentDocument, out); } catch (e) {}
          }
        }
      };

      // The controls of the page, in document order. A control's place in
      // this list is its number.
      const controls = () => {
        const all = [];
        walk(document, all);
        const list = all.filter((el) => isBox(el) ? el.isConnected : shown(el));
        window.__turtleControls = list;
        return list;
      };

      const secret = (el) => {
        if (el.tagName !== 'INPUT' && el.tagName !== 'TEXTAREA') return false;
        const type = (el.getAttribute('type') || '').toLowerCase();
        const auto = (el.getAttribute('autocomplete') || '').toLowerCase();
        return type === 'password' ||
          /(^|\s)(current-password|new-password|one-time-code|cc-[a-z-]+)(\s|$)/.test(auto);
      };

      const role = (el) => {
        const tag = el.tagName.toLowerCase();
        if (secret(el)) return 'secret field';
        const given = el.getAttribute('role');
        if (given) return given;
        if (tag === 'input') {
          const type = (el.getAttribute('type') || 'text').toLowerCase();
          if (['submit', 'button', 'reset', 'image'].includes(type)) return 'button';
          if (['checkbox', 'radio', 'file', 'range', 'color', 'date', 'time'].includes(type)) return type;
          return 'textbox';
        }
        if (tag === 'a') return 'link';
        if (tag === 'select') return 'select';
        if (tag === 'textarea' || el.isContentEditable) return 'textbox';
        if (tag === 'button' || tag === 'summary') return 'button';
        return 'clickable';
      };

      const name = (el) => {
        const doc = el.ownerDocument;
        const tag = el.tagName;
        let n = el.getAttribute('aria-label');
        if (!n) {
          const ids = el.getAttribute('aria-labelledby');
          if (ids) {
            n = ids.split(/\s+/).map((id) => {
              const label = doc.getElementById(id);
              return label ? label.innerText : '';
            }).join(' ');
          }
        }
        if (!n && el.labels && el.labels.length) n = el.labels[0].innerText;
        if (!n && tag === 'INPUT' && ['submit', 'button', 'reset'].includes(el.type)) n = el.value;
        if (!n && (tag === 'INPUT' || tag === 'TEXTAREA')) n = el.placeholder;
        if (!n && tag !== 'INPUT' && tag !== 'TEXTAREA' && tag !== 'SELECT') {
          n = el.innerText || el.textContent;
        }
        if (!n || !String(n).trim()) {
          const image = el.querySelector ? el.querySelector('img[alt]') : null;
          const drawn = el.querySelector ? el.querySelector('svg title') : null;
          n = el.getAttribute('title') || (image && image.alt) || (drawn && drawn.textContent) ||
            el.getAttribute('name') || el.id || '';
        }
        if ((!n || !String(n).trim()) && tag === 'A') {
          n = (el.getAttribute('href') || '').split(/[?#]/)[0].slice(-40);
        }
        return clean(n, 80);
      };

      const describe = (el) => {
        let s = role(el) + ' "' + name(el) + '"';
        if (secret(el)) return s + ' (the user fills this in)';
        const tag = el.tagName;
        if (isBox(el)) {
          if (el.checked) s += ' checked';
        } else if (tag === 'INPUT' || tag === 'TEXTAREA') {
          const plain = !['submit', 'button', 'reset', 'image', 'file'].includes(el.type);
          if (plain && el.value) s += ' value="' + clean(el.value, 60) + '"';
        } else if (tag === 'SELECT') {
          const chosen = el.selectedOptions[0];
          s += ' value="' + clean(chosen ? chosen.text : '', 40) + '"';
          const options = Array.from(el.options).slice(0, 12).map((o) => clean(o.text, 30));
          s += ' options: ' + options.join(' | ') + (el.options.length > 12 ? ' | …' : '');
        }
        if (el.getAttribute('aria-checked') === 'true') s += ' checked';
        if (el.getAttribute('aria-selected') === 'true') s += ' selected';
        const expanded = el.getAttribute('aria-expanded');
        if (expanded === 'true') s += ' expanded';
        if (expanded === 'false') s += ' collapsed';
        if (el.disabled || el.getAttribute('aria-disabled') === 'true') s += ' disabled';
        return s;
      };

      const snapshot = (filter, limit) => {
        const list = controls();
        const wanted = String(filter || '').toLowerCase();
        const lines = [];
        let more = 0;
        list.forEach((el, i) => {
          const line = '[' + i + '] ' + describe(el);
          if (wanted && !line.toLowerCase().includes(wanted)) return;
          if (lines.length >= limit) { more += 1; return; }
          lines.push(line);
        });
        if (!lines.length) {
          return wanted ? 'No control here matches "' + filter + '".' : 'This page has no controls.';
        }
        if (more) lines.push('… and ' + more + ' more. Narrow it down: turtle-browser find <text>');
        return lines.join('\n');
      };

      const active = () => {
        let a = document.activeElement;
        while (a) {
          if (a.shadowRoot && a.shadowRoot.activeElement) {
            a = a.shadowRoot.activeElement;
          } else if (a.tagName === 'IFRAME') {
            let inner = null;
            try { inner = a.contentDocument && a.contentDocument.activeElement; } catch (e) {}
            if (!inner || inner === a.contentDocument.body) break;
            a = inner;
          } else {
            break;
          }
        }
        return a;
      };

      // The control a program means: a number from the last list, the
      // name of one, or nothing for the one that has the focus.
      const resolve = (target, byText) => {
        const wanted = String(target === undefined || target === null ? '' : target).trim();
        if (!wanted) {
          const a = active();
          if (!a || a === document.body) throw new Error('Nothing has the focus. Say which control.');
          return a;
        }

        if (!byText && /^\d+$/.test(wanted)) {
          const el = (window.__turtleControls || [])[Number(wanted)];
          if (!el || !el.isConnected) {
            throw new Error('There is no control ' + wanted + ' on this page now. List them again: turtle-browser elements');
          }
          return el;
        }

        const list = controls();
        const lower = wanted.toLowerCase();
        let hits = list.filter((el) => name(el).toLowerCase() === lower);
        if (!hits.length) hits = list.filter((el) => name(el).toLowerCase().includes(lower));
        // Of a control and one inside it with the same name, the inner.
        hits = hits.filter((h) => !hits.some((o) => o !== h && h.contains(o)));
        if (!hits.length) throw new Error('No control here is named "' + wanted + '".');
        if (hits.length > 1) {
          const lines = hits.slice(0, 10).map((el) => '[' + list.indexOf(el) + '] ' + describe(el));
          throw new Error('More than one control matches "' + wanted + '". Use a number:\n' + lines.join('\n'));
        }
        return hits[0];
      };

      const click = (target, byText) => {
        const el = resolve(target, byText);
        if (el.disabled) throw new Error('That control is disabled: ' + describe(el));
        el.scrollIntoView({block: 'center', inline: 'center'});
        const win = view(el);
        const r = el.getBoundingClientRect();
        const at = {
          bubbles: true, cancelable: true, composed: true, view: win,
          clientX: r.left + r.width / 2, clientY: r.top + r.height / 2,
          button: 0, buttons: 1, pointerId: 1, pointerType: 'mouse', isPrimary: true,
        };
        const up = Object.assign({}, at, {buttons: 0});
        el.dispatchEvent(new win.PointerEvent('pointerover', at));
        el.dispatchEvent(new win.MouseEvent('mouseover', at));
        el.dispatchEvent(new win.PointerEvent('pointerdown', at));
        el.dispatchEvent(new win.MouseEvent('mousedown', at));
        if (typeof el.focus === 'function') el.focus({preventScroll: true});
        el.dispatchEvent(new win.PointerEvent('pointerup', up));
        el.dispatchEvent(new win.MouseEvent('mouseup', up));
        if (typeof el.click === 'function') el.click();
        else el.dispatchEvent(new win.MouseEvent('click', up));
        return 'clicked ' + describe(el);
      };

      const type = (target, byText, text, append) => {
        const el = resolve(target, byText);
        if (secret(el)) {
          throw new Error('That field is for a password, a code or card details, which the user ' +
            'enters themselves. Ask them to fill it in in the browser pane.');
        }
        const win = view(el);
        const tag = el.tagName;
        if (typeof el.focus === 'function') el.focus();
        if (tag === 'INPUT' || tag === 'TEXTAREA') {
          if (['checkbox', 'radio', 'file', 'submit', 'button', 'reset', 'image'].includes(el.type)) {
            throw new Error('That control takes no text: ' + describe(el));
          }
          // Past the page's own wrapper of `value`, or a framework such
          // as React doesn't see that the field changed.
          const owner = tag === 'INPUT' ? win.HTMLInputElement : win.HTMLTextAreaElement;
          const set = Object.getOwnPropertyDescriptor(owner.prototype, 'value').set;
          set.call(el, append ? el.value + text : text);
          el.dispatchEvent(new win.InputEvent('input', {
            bubbles: true, composed: true, inputType: 'insertText', data: text,
          }));
          el.dispatchEvent(new win.Event('change', {bubbles: true}));
        } else if (el.isContentEditable) {
          const doc = el.ownerDocument;
          const selection = win.getSelection();
          const range = doc.createRange();
          range.selectNodeContents(el);
          if (append) range.collapse(false);
          selection.removeAllRanges();
          selection.addRange(range);
          doc.execCommand('insertText', false, text);
        } else {
          throw new Error('That control takes no text: ' + describe(el));
        }
        return 'typed into ' + describe(el);
      };

      const select = (target, byText, option) => {
        const el = resolve(target, byText);
        if (el.tagName !== 'SELECT') {
          throw new Error('That is not a plain select. Click it, then click the option: ' + describe(el));
        }
        const win = view(el);
        const lower = String(option).toLowerCase().trim();
        const options = Array.from(el.options);
        const found = options.find((o) => o.text.trim().toLowerCase() === lower || o.value.toLowerCase() === lower) ||
          options.find((o) => o.text.toLowerCase().includes(lower));
        if (!found) throw new Error('No option "' + option + '" in ' + describe(el));
        el.value = found.value;
        el.dispatchEvent(new win.Event('input', {bubbles: true}));
        el.dispatchEvent(new win.Event('change', {bubbles: true}));
        return 'chose ' + describe(el);
      };

      const KEYS = {
        Enter: 13, Escape: 27, Tab: 9, Backspace: 8, Delete: 46, ' ': 32,
        ArrowUp: 38, ArrowDown: 40, ArrowLeft: 37, ArrowRight: 39,
        Home: 36, End: 35, PageUp: 33, PageDown: 34,
      };
      const ALIASES = {
        enter: 'Enter', return: 'Enter', esc: 'Escape', escape: 'Escape', tab: 'Tab',
        backspace: 'Backspace', delete: 'Delete', space: ' ',
        up: 'ArrowUp', down: 'ArrowDown', left: 'ArrowLeft', right: 'ArrowRight',
        home: 'Home', end: 'End', pageup: 'PageUp', pagedown: 'PageDown',
      };

      const key = (given, target, byText) => {
        const k = ALIASES[String(given).toLowerCase()] || String(given);
        if (!(k in KEYS) && k.length !== 1) throw new Error('turtle-browser has no key "' + given + '".');
        const wanted = String(target === undefined || target === null ? '' : target).trim();
        const el = wanted ? resolve(wanted, byText) : (active() || document.body);
        const win = view(el);
        const code = KEYS[k] || k.toUpperCase().charCodeAt(0);
        const make = (kind) => {
          const event = new win.KeyboardEvent(kind, {
            key: k, code: k === ' ' ? 'Space' : (k.length === 1 ? 'Key' + k.toUpperCase() : k),
            bubbles: true, cancelable: true, composed: true, view: win,
          });
          for (const property of ['keyCode', 'which']) {
            Object.defineProperty(event, property, {get: () => code});
          }
          return event;
        };
        const went = el.dispatchEvent(make('keydown'));
        if (went) el.dispatchEvent(make('keypress'));
        el.dispatchEvent(make('keyup'));
        // A made-up key press doesn't do what the browser does by itself
        // for a real one, so do that here.
        if (went && k === 'Enter') {
          if (el.tagName === 'INPUT' && el.form) {
            if (typeof el.form.requestSubmit === 'function') el.form.requestSubmit();
            else el.form.submit();
          } else if (el.tagName === 'BUTTON' || el.tagName === 'A' || el.getAttribute('role') === 'button') {
            el.click();
          }
        }
        return 'pressed ' + (k === ' ' ? 'Space' : k);
      };

      const scroll = (to) => {
        const wanted = String(to || 'down').toLowerCase();
        if (/^\d+$/.test(wanted)) {
          const el = resolve(wanted, false);
          el.scrollIntoView({block: 'center'});
          return 'scrolled to ' + describe(el);
        }

        // What scrolls: the nearest scrolling box around the middle of
        // the page, or the page itself.
        let box = document.elementFromPoint(window.innerWidth / 2, window.innerHeight / 2);
        while (box && box !== document.body && box !== document.documentElement) {
          const s = getComputedStyle(box);
          if (/(auto|scroll)/.test(s.overflowY) && box.scrollHeight > box.clientHeight + 4) break;
          box = box.parentElement;
        }
        if (!box || box === document.body) box = document.scrollingElement || document.documentElement;

        const page = box.clientHeight * 0.85;
        if (wanted === 'top') box.scrollTop = 0;
        else if (wanted === 'bottom') box.scrollTop = box.scrollHeight;
        else if (wanted === 'up') box.scrollTop -= page;
        else box.scrollTop += page;
        const end = Math.max(box.scrollHeight - box.clientHeight, 0);
        return 'scrolled: at ' + Math.round(box.scrollTop) + ' of ' + Math.round(end);
      };

      // Text inside components that keep their content out of the page's
      // own tree, which `innerText` of the page leaves out.
      const hiddenText = (root, out) => {
        for (const el of root.querySelectorAll('*')) {
          if (!el.shadowRoot) continue;
          const parts = [];
          for (const child of el.shadowRoot.children) {
            if (child.tagName !== 'STYLE' && child.tagName !== 'SCRIPT' && child.innerText) {
              parts.push(child.innerText);
            }
          }
          const s = parts.join('\n').trim();
          if (s) out.push(s);
          hiddenText(el.shadowRoot, out);
        }
      };

      const fullText = () => {
        let t = document.body ? document.body.innerText : '';
        const inside = [];
        hiddenText(document, inside);
        if (inside.length) t += '\n\n' + inside.join('\n');
        for (const frame of document.querySelectorAll('iframe')) {
          try {
            const doc = frame.contentDocument;
            const s = doc && doc.body ? doc.body.innerText.trim() : '';
            if (s) t += '\n\n[frame]\n' + s;
          } catch (e) {}
        }
        return t.replace(/[ \t]+\n/g, '\n').replace(/\n{3,}/g, '\n\n').trim();
      };

      const text = (max, offset) => {
        const t = fullText();
        const end = offset + max;
        let part = t.slice(offset, end);
        if (end < t.length) {
          part += '\n\n[' + (t.length - end) + ' more characters: turtle-browser text --offset ' + end + ']';
        }
        return part || '(the page has no text)';
      };

      const hasText = (wanted) => fullText().toLowerCase().includes(String(wanted).toLowerCase());

      const asksForSecret = () => {
        const all = [];
        walk(document, all);
        return all.some((el) => secret(el) && shown(el));
      };

      const format = (value) => {
        if (typeof value === 'string') return value;
        if (value === undefined) return 'undefined';
        try {
          const s = JSON.stringify(value, null, 1);
          return s === undefined ? String(value) : s;
        } catch (e) {
          return String(value);
        }
      };

      return {snapshot, click, type, select, key, scroll, text, hasText, asksForSecret, format};
    })();
    """#
}
