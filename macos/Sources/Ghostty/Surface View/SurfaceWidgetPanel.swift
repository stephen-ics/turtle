import SwiftUI
import WebKit

extension Ghostty {
    /// Turtle: an HTML file that a program in a terminal asked to show. It is
    /// drawn in a panel beside the terminal, where the user can interact
    /// with it.
    struct Widget: Equatable {
        let url: URL

        /// Goes up each time the same file is shown again, to reload it.
        var revision: Int = 0
    }

    /// Turtle: a widget drawn in the terminal's text, over the placeholder
    /// the program printed for it.
    struct InlineWidget: Identifiable, Equatable {
        /// The name the placeholder uses for the page. See `id(for:)`.
        let id: String
        var widget: Widget

        /// Where the placeholder was last seen, and whether it is on
        /// screen now. The web view stays alive while it is not, so the
        /// page keeps its state when the text scrolls away and back.
        var frame: Frame?
        var visible = false

        struct Frame: Equatable {
            /// The part of the placeholder that is on screen, in the
            /// surface's coordinates, from its top left.
            var rect: CGRect

            /// How much of the page is above that part, and how tall the
            /// whole page is.
            var offset: CGFloat
            var totalHeight: CGFloat
        }

        /// The id of a page: its file name without the extension, with
        /// anything but letters, digits, `-` and `_` made a `-`, cut to 24
        /// characters. `turtle-show` prints placeholders by the same rule.
        static func id(for url: URL) -> String {
            let stem = url.deletingPathExtension().lastPathComponent
            let cleaned = stem.unicodeScalars.map { scalar -> Character in
                let allowed = scalar.isASCII &&
                    (CharacterSet.alphanumerics.contains(scalar) || scalar == "-" || scalar == "_")
                return allowed ? Character(scalar) : "-"
            }
            return String(String(cleaned).prefix(24))
        }
    }

    /// Turtle: draws an inline widget over its placeholder. Only the part
    /// of the placeholder on screen is given to us, so the page is shifted
    /// up inside a window of that size.
    struct InlineWidgetView: View {
        let item: InlineWidget
        let background: Color

        /// The terminal the widget is drawn in, which gets the scroll
        /// wheel so that the text scrolls with the pointer over a widget.
        let terminal: NSView
        let onPrompt: (String) -> Void

        var body: some View {
            if let frame = item.frame {
                WidgetWebView(
                    widget: item.widget,
                    reloads: 0,
                    background: NSColor(background),
                    title: .constant(""),
                    scrollTarget: terminal,
                    onPrompt: onPrompt)
                    .frame(width: frame.rect.width, height: frame.totalHeight)
                    .offset(y: -frame.offset)
                    .frame(width: frame.rect.width, height: frame.rect.height, alignment: .top)
                    .background(background)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .strokeBorder(Color(NSColor.separatorColor), lineWidth: 1)
                    )
                    .position(x: frame.rect.midX, y: frame.rect.midY)
                    .opacity(item.visible ? 1 : 0)
                    .allowsHitTesting(item.visible)
            }
        }
    }

    /// Turtle: the panel beside a terminal that shows its widget.
    struct SurfaceWidgetPanel: View {
        let widget: Widget

        /// The width of the whole split, which the panel shares with the
        /// terminal.
        let availableWidth: CGFloat

        /// The terminal's background color. The page is drawn over it.
        let background: Color

        /// Called with text the page wants typed into the terminal.
        let onPrompt: (String) -> Void
        let onClose: () -> Void

        /// The width the user dragged the panel to, if they did.
        @State private var customWidth: CGFloat?
        @State private var dragStartWidth: CGFloat?
        @State private var reloads = 0
        @State private var title = ""

        /// The least room left for the terminal.
        private static let minTerminalWidth: CGFloat = 240
        private static let minWidth: CGFloat = 200

        private var width: CGFloat {
            let most = max(availableWidth - Self.minTerminalWidth, availableWidth / 3)
            let wanted = customWidth ?? availableWidth * 0.45
            return min(max(wanted, Self.minWidth), most)
        }

        var body: some View {
            HStack(spacing: 0) {
                resizeHandle

                VStack(spacing: 0) {
                    header
                    Divider()
                    WidgetWebView(
                        widget: widget,
                        reloads: reloads,
                        background: NSColor(background),
                        title: $title,
                        onPrompt: onPrompt)
                }
            }
            .frame(width: width)
            .background(background)
        }

        private var header: some View {
            HStack(spacing: 8) {
                Text(title.isEmpty ? widget.url.lastPathComponent : title)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(widget.url.path)

                Spacer(minLength: 4)

                headerButton("arrow.clockwise", help: "Reload") { reloads += 1 }
                headerButton("safari", help: "Open in browser") {
                    NSWorkspace.shared.open(widget.url)
                }
                headerButton("xmark", help: "Close", action: onClose)
            }
            .padding(.horizontal, 8)
            .frame(height: 24)
            .foregroundStyle(.secondary)
        }

        private func headerButton(
            _ symbol: String,
            help: String,
            action: @escaping () -> Void
        ) -> some View {
            Button(action: action) {
                Image(systemName: symbol)
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(help)
            .accessibilityLabel(help)
        }

        /// The left edge of the panel, which drags to resize it.
        private var resizeHandle: some View {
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
                            customWidth = start - drag.translation.width
                        }
                        .onEnded { _ in
                            dragStartWidth = nil
                            customWidth = width
                        }
                )
        }
    }

    /// The web view of a widget panel.
    struct WidgetWebView: NSViewRepresentable {
        let widget: Widget
        let reloads: Int
        let background: NSColor
        @Binding var title: String

        /// If set, the scroll wheel goes to this view instead of scrolling
        /// the page. An inline widget is exactly as tall as its place in
        /// the text, so scrolling over it should move the text.
        var scrollTarget: NSView?
        let onPrompt: (String) -> Void

        /// The name pages reach Turtle by: `webkit.messageHandlers.turtle`.
        static let handlerName = "turtle"

        func makeCoordinator() -> Coordinator {
            Coordinator()
        }

        func makeNSView(context: Context) -> WKWebView {
            let configuration = WKWebViewConfiguration()
            configuration.userContentController.add(context.coordinator, name: Self.handlerName)
            configuration.userContentController.addUserScript(WKUserScript(
                source: Self.bridgeScript(background: background),
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true))

            let view = ScrollForwardingWebView(frame: .zero, configuration: configuration)
            view.scrollTarget = scrollTarget
            view.navigationDelegate = context.coordinator
            // Let the terminal's background show through pages that set none.
            view.setValue(false, forKey: "drawsBackground")
            context.coordinator.webView = view
            return view
        }

        func updateNSView(_ view: WKWebView, context: Context) {
            (view as? ScrollForwardingWebView)?.scrollTarget = scrollTarget
            context.coordinator.onPrompt = onPrompt
            context.coordinator.onTitle = { title = $0 }
            context.coordinator.show(widget, reloads: reloads)
        }

        static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
            coordinator.stop()
            view.configuration.userContentController.removeScriptMessageHandler(forName: handlerName)
        }

        /// What every page gets before its own content: the terminal's
        /// colors as CSS variables, readable defaults that the page's own
        /// styles override, and `sendPrompt`.
        static func bridgeScript(background: NSColor) -> String {
            let color = background.usingColorSpace(.sRGB) ?? .black
            let luminance = 0.2126 * color.redComponent
                + 0.7152 * color.greenComponent
                + 0.0722 * color.blueComponent
            let dark = luminance < 0.5
            let backgroundHex = String(
                format: "#%02x%02x%02x",
                Int(round(color.redComponent * 255)),
                Int(round(color.greenComponent * 255)),
                Int(round(color.blueComponent * 255)))
            let foregroundHex = dark ? "#e6e6e6" : "#1f1f1f"
            let css = """
            :root{color-scheme:\(dark ? "dark" : "light");\
            --turtle-background:\(backgroundHex);--turtle-foreground:\(foregroundHex)}\
            html{background:transparent}\
            body{color:var(--turtle-foreground);margin:12px;\
            font:13px/1.45 -apple-system,system-ui,sans-serif}
            """
            return """
            (function () {
              var style = document.createElement('style');
              style.textContent = '\(css)';
              document.documentElement.appendChild(style);
              window.sendPrompt = function (text) {
                window.webkit.messageHandlers.\(handlerName).postMessage({
                  type: 'prompt', text: String(text)
                });
              };
            })();
            """
        }

        /// Make text from a page safe to type into a terminal as one line:
        /// no control characters, so it can't press keys or send escape
        /// sequences, and not arbitrarily long.
        static func promptText(_ text: String) -> String {
            var scalars = String.UnicodeScalarView()
            for scalar in text.unicodeScalars {
                switch scalar.properties.generalCategory {
                case .control, .format, .lineSeparator, .paragraphSeparator,
                     .surrogate, .privateUse, .unassigned:
                    // A line break or tab becomes a space. The rest is dropped.
                    if scalar == "\n" || scalar == "\r" || scalar == "\t" {
                        scalars.append(" ")
                    }
                default:
                    scalars.append(scalar)
                }
            }
            let line = String(scalars).trimmingCharacters(in: .whitespaces)
            return String(line.prefix(2000))
        }

        /// A web view that can hand the scroll wheel to another view.
        final class ScrollForwardingWebView: WKWebView {
            weak var scrollTarget: NSView?

            override func scrollWheel(with event: NSEvent) {
                if let scrollTarget {
                    scrollTarget.scrollWheel(with: event)
                } else {
                    super.scrollWheel(with: event)
                }
            }
        }

        final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
            weak var webView: WKWebView?
            var onPrompt: ((String) -> Void)?
            var onTitle: ((String) -> Void)?

            private var shown: Widget?
            private var shownReloads = 0
            private var modified: Date?
            private var timer: Timer?

            /// Load the widget's file if it isn't the one on screen, or if a
            /// reload was asked for.
            func show(_ widget: Widget, reloads: Int) {
                guard widget != shown || reloads != shownReloads else { return }
                shown = widget
                shownReloads = reloads
                load()

                // Reload when the file changes, so a program can update its
                // widget by writing the file again.
                if timer == nil {
                    timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                        self?.reloadIfChanged()
                    }
                }
            }

            func stop() {
                timer?.invalidate()
                timer = nil
            }

            private func load() {
                guard let url = shown?.url else { return }
                modified = Self.modificationDate(of: url)
                // The page may read what is next to it, for its own images
                // and scripts, and nothing else on the disk.
                webView?.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
            }

            private func reloadIfChanged() {
                guard let url = shown?.url else { return }
                let now = Self.modificationDate(of: url)
                if let now, now != modified {
                    load()
                }
            }

            private static func modificationDate(of url: URL) -> Date? {
                try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            }

            func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
                onTitle?(webView.title ?? "")
            }

            /// Keep the panel on local files. A link to a website opens in
            /// the user's browser. Frames inside the page may load anything.
            func webView(
                _ webView: WKWebView,
                decidePolicyFor action: WKNavigationAction,
                decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
            ) {
                guard let url = action.request.url else {
                    decisionHandler(.cancel)
                    return
                }

                let mainFrame = action.targetFrame?.isMainFrame ?? true
                let scheme = url.scheme?.lowercased() ?? ""
                if !mainFrame || url.isFileURL || scheme == "about" {
                    // A link that wants a new window has no frame to load in.
                    decisionHandler(action.targetFrame == nil ? .cancel : .allow)
                    return
                }

                if scheme == "http" || scheme == "https" || scheme == "mailto" {
                    NSWorkspace.shared.open(url)
                }
                decisionHandler(.cancel)
            }

            func userContentController(
                _ controller: WKUserContentController,
                didReceive message: WKScriptMessage
            ) {
                // Only the local file the program showed may type into the
                // terminal, not a frame or a page it navigated to.
                guard message.name == WidgetWebView.handlerName,
                      message.frameInfo.isMainFrame,
                      message.frameInfo.request.url?.isFileURL == true,
                      let body = message.body as? [String: Any],
                      body["type"] as? String == "prompt",
                      let text = body["text"] as? String else { return }

                let line = WidgetWebView.promptText(text)
                guard !line.isEmpty else { return }
                onPrompt?(line)
            }
        }
    }
}
