import Foundation
import GhosttyKit
import SwiftUI

extension Ghostty {
    class OSSurfaceView: NSView, ObservableObject {
        typealias ID = UUID

        /// Unique ID per surface
        let id: UUID

        // The current pwd of the surface as defined by the pty. This can be
        // changed with escape codes.
        @Published var pwd: String?

        // The cell size of this surface. This is set by the core when the
        // surface is first created and any time the cell size changes (i.e.
        // when the font size changes). This is used to allow windows to be
        // resized in discrete steps of a single cell.
        @Published var cellSize: CGSize = .zero

        // The health state of the surface. This currently only reflects the
        // renderer health. In the future we may want to make this an enum.
        @Published var healthy: Bool = true

        // Any error while initializing the surface.
        @Published var error: Error?

        // The hovered URL string
        @Published var hoverUrl: String?

        // The progress report (if any)
        @Published var progressReport: Action.ProgressReport?

        // The currently active key tables. Empty if no tables are active.
        @Published var keyTables: [String] = []

        // The current search state. When non-nil, the search overlay should be shown.
        @Published var searchState: SearchState?

        // The time this surface last became focused. This is a ContinuousClock.Instant
        // on supported platforms.
        @Published var focusInstant: ContinuousClock.Instant?

        // Returns sizing information for the surface. This is the raw C
        // structure because I'm lazy.
        @Published var surfaceSize: ghostty_surface_size_s?

        /// True when the surface is in readonly mode.
        @Published private(set) var readonly: Bool = false

        /// True when the surface should show a highlight effect (e.g., when presented via goto_split).
        @Published private(set) var highlighted: Bool = false

        /// A message sent from `ghostty_surface_t` when a child process exited
        @Published private(set) var childExitedMessage: ChildExitedMessage?

        /// Turtle: files a program in this terminal asked to show, oldest first.
        @Published private(set) var media: [MediaItem] = []

        /// Turtle: the HTML file shown in a panel beside this terminal, if any.
        @Published private(set) var widget: Widget?

        /// Turtle: the pages programs in this terminal showed as widgets,
        /// oldest first. Each is drawn over its placeholder in the text
        /// while the core says that is on screen.
        @Published private(set) var inlineWidgets: [InlineWidget] = []

        /// The most inline widgets kept per surface. Each holds a web view.
        private static let inlineWidgetLimit = 8

        /// The most media kept per surface. Older items are dropped.
        private static let mediaLimit = 50

        var surface: ghostty_surface_t? {
            nil
        }

        init(id: UUID?, frame: CGRect) {
            self.id = id ?? UUID()
            super.init(frame: frame)

            // Before we initialize the surface we want to register our notifications
            // so there is no window where we can't receive them.
            let center = NotificationCenter.default
            center.addObserver(
                self,
                selector: #selector(ghosttyDidChangeReadonly(_:)),
                name: .ghosttyDidChangeReadonly,
                object: self,
            )
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) is not supported for this view")
        }

        deinit {
            NotificationCenter.default
                .removeObserver(self)

            // Turtle: a terminal's browser tab goes with it.
            let id = self.id
            Task { @MainActor in
                BrowserStore.shared.remove(surfaceID: id)
            }
        }

        @objc private func ghosttyDidChangeReadonly(_ notification: Foundation.Notification) {
            guard let value = notification.userInfo?[Foundation.Notification.Name.ReadonlyKey] as? Bool else { return }
            readonly = value
        }

        /// Turtle: show the file at `path` next to this terminal. An HTML file
        /// opens as the widget in the panel beside it, and anything else goes
        /// in the media tray. An empty path clears the tray and the widget.
        /// Anything that isn't a readable file is ignored, since the path
        /// comes from whatever runs in the terminal.
        ///
        /// `inTray` is false for a file the terminal already drew as a
        /// thumbnail in its text. It is remembered, so Quick Look can step
        /// through it, but gets no thumbnail of its own.
        func showMedia(path: String, inTray: Bool = true) {
            guard !path.isEmpty else {
                media.removeAll { $0.inTray }
                widget = nil
                return
            }

            let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
                  !isDirectory.boolValue,
                  FileManager.default.isReadableFile(atPath: url.path) else { return }

            if ["html", "htm"].contains(url.pathExtension.lowercased()) {
                registerInlineWidget(url: url)
                return
            }

            // Showing a file again moves it to the front instead of repeating it.
            media.removeAll { $0.url == url }
            media.append(MediaItem(url: url, inTray: inTray))
            if media.count > Self.mediaLimit {
                media.removeFirst(media.count - Self.mediaLimit)
            }
        }

        /// Turtle: open the file at `path` in Quick Look, among the rest of
        /// this surface's media. This is what a click on a thumbnail in the
        /// terminal does.
        func openMedia(path: String) {
            let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
            if !media.contains(where: { $0.url == url }) {
                showMedia(path: path, inTray: false)
            }
            guard let item = media.first(where: { $0.url == url }) else { return }
            MediaPreview.shared.show(media, selecting: item)
        }

        /// Turtle: close the widget panel.
        func closeWidget() {
            widget = nil
        }

        /// Turtle: show the page at `path` in the panel beside this terminal.
        func showPanelWidget(path: String) {
            let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
            guard ["html", "htm"].contains(url.pathExtension.lowercased()),
                  FileManager.default.isReadableFile(atPath: url.path) else { return }
            // Showing the same file again reloads it.
            let revision = widget?.url == url ? (widget?.revision ?? 0) + 1 : 0
            widget = Widget(url: url, revision: revision)
        }

        /// Turtle: remember a page as an inline widget. It appears once its
        /// placeholder, which names it by `InlineWidget.id(for:)`, is on
        /// screen.
        private func registerInlineWidget(url: URL) {
            let id = InlineWidget.id(for: url)
            if let index = inlineWidgets.firstIndex(where: { $0.id == id }) {
                // Showing the same file again reloads it.
                var item = inlineWidgets[index]
                let revision = item.widget.url == url ? item.widget.revision + 1 : 0
                item.widget = Widget(url: url, revision: revision)
                inlineWidgets[index] = item
                return
            }

            inlineWidgets.append(InlineWidget(id: id, widget: Widget(url: url)))
            if inlineWidgets.count > Self.inlineWidgetLimit {
                inlineWidgets.removeFirst(inlineWidgets.count - Self.inlineWidgetLimit)
            }
        }

        /// Turtle: the core found, moved or lost a widget's placeholder.
        /// `message` is `ID X Y WIDTH HEIGHT OFFSET TOTAL`, in pixels.
        func setWidgetFrame(_ message: String) {
            let parts = message.split(separator: " ")
            guard parts.count == 7 else { return }
            let numbers = parts.dropFirst().compactMap { Double($0) }
            guard numbers.count == 6 else { return }
            guard let index = inlineWidgets.firstIndex(where: { $0.id == parts[0] }) else { return }

            guard numbers[3] > 0 else {
                inlineWidgets[index].visible = false
                return
            }

            let rect = convertFromBacking(NSRect(
                x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3]))
            let scale = convertFromBacking(NSSize(width: numbers[4], height: numbers[5]))
            inlineWidgets[index].frame = InlineWidget.Frame(
                rect: CGRect(x: rect.minX, y: abs(rect.minY), width: rect.width, height: abs(rect.height)),
                offset: abs(scale.width),
                totalHeight: abs(scale.height))
            inlineWidgets[index].visible = true
        }

        /// Triggers a brief highlight animation on this surface.
        func highlight() {
            highlighted = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                self?.highlighted = false
            }
        }

        func setChildExitedMessage(_ message: ChildExitedMessage) {
            self.childExitedMessage = message
        }

        @MainActor
        func endSearch() {
            searchState = nil
        }

        // MARK: - Placeholders

        func focusDidChange(_ focused: Bool) {}

        func sizeDidChange(_ size: CGSize) {}
    }
}

// MARK: Search State

extension Ghostty.OSSurfaceView {
    @MainActor class SearchState: ObservableObject {

        /// We should always change needle's text and its selection together
        struct Needle: Equatable {
            var text: String
            var selection: Range<String.Index>?

            static let empty = Needle(text: "", selection: nil)
        }

        /// The pasteboard used to persist the search needle.
        ///
        /// The `.find` pasteboard lets us sync our needle across the system and other find bars.
        private let pasteboard: NSPasteboard

        @Published var needle = Needle.empty

        @Published var selected: UInt?
        @Published var total: UInt?

        init(
            from startSearch: Ghostty.Action.StartSearch,
            pasteboard: NSPasteboard? = nil
        ) {
            self.pasteboard = pasteboard ?? .find
            if !startSearch.needle.isEmpty {
                setNeedle(startSearch.needle)
                writePasteboardNeedle()
            } else {
                readPasteboardNeedle()
            }
        }

        /// Replaces the search needle while keeping its selection valid.
        func setNeedle(_ needle: String, selectAll: Bool = false) {
            self.needle = .init(
                text: needle,
                selection: selectAll ? needle.startIndex..<needle.endIndex : nil
            )
        }

        func readPasteboardNeedle() {
            let pasteboardNeedle = pasteboard.string
            if let pasteboardNeedle, pasteboardNeedle != needle.text {
                setNeedle(pasteboardNeedle, selectAll: true)
            }
        }

        func writePasteboardNeedle() {
            pasteboard.string = needle.text
        }
    }

    func navigateSearchToNext() -> Bool {
        guard let surface = self.surface else { return false }
        let action = "navigate_search:next"
        if !ghostty_surface_binding_action(surface, action, UInt(action.lengthOfBytes(using: .utf8))) {
            AppDelegate.logger.warning("action failed action=\(action, privacy: .public)")
            return false
        }
        return true
    }

    func navigateSearchToPrevious() -> Bool {
        guard let surface = self.surface else { return false }
        let action = "navigate_search:previous"
        if !ghostty_surface_binding_action(surface, action, UInt(action.lengthOfBytes(using: .utf8))) {
            AppDelegate.logger.warning("action failed action=\(action, privacy: .public)")
            return false
        }
        return true
    }
}
