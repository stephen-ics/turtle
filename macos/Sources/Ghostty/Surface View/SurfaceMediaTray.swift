import Quartz
import QuickLookThumbnailing
import SwiftUI
import UniformTypeIdentifiers

extension Ghostty {
    /// Turtle: a file that a program in a terminal asked to show the user,
    /// such as an image a coding agent just looked at.
    struct MediaItem: Identifiable, Equatable {
        let id = UUID()
        let url: URL

        /// False if the terminal draws this file's thumbnail in its text,
        /// in which case the tray leaves it out.
        var inTray = true

        /// True for files that play, which get a play mark on their thumbnail.
        var isVideo: Bool {
            guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
            return type.conforms(to: .audiovisualContent)
        }
    }

    /// Turtle: thumbnails of the newest media of a surface, stacked in its
    /// top right corner under the label. Clicking one opens it in Quick Look,
    /// where the arrow keys step through everything the surface was shown.
    struct SurfaceMediaTray: View {
        /// Everything shown to the surface, oldest first.
        let items: [MediaItem]

        /// The height to leave free at the top, for the label and its menu.
        let topInset: CGFloat

        let onOpen: (MediaItem) -> Void
        let onClear: () -> Void

        @State private var hovering = false

        /// How many thumbnails are drawn. Older items stay reachable from
        /// Quick Look.
        static let visibleCount = 3

        var body: some View {
            let shown = Array(items.suffix(Self.visibleCount).reversed())
            let hidden = items.count - shown.count

            VStack(alignment: .trailing, spacing: 6) {
                ForEach(shown) { item in
                    MediaThumbnail(item: item)
                        .onTapGesture { onOpen(item) }
                        .backport.pointerStyle(.link)
                        .help(item.url.lastPathComponent)
                }

                if hidden > 0 || hovering {
                    HStack(spacing: 4) {
                        if hidden > 0, let oldest = items.first {
                            chip(Text("+\(hidden)"))
                                .onTapGesture { onOpen(oldest) }
                                .help("Open the earlier ones")
                        }
                        if hovering {
                            chip(Image(systemName: "xmark"))
                                .onTapGesture { onClear() }
                                .help("Clear")
                        }
                    }
                    .backport.pointerStyle(.link)
                }
            }
            .onHover { hovering = $0 }
            .padding(.top, topInset)
            .padding(.trailing, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Media shown by the terminal")
        }

        private func chip(_ content: some View) -> some View {
            content
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.white.opacity(0.9))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill(.black.opacity(0.6)))
                .contentShape(Capsule())
        }
    }

    /// One thumbnail of the tray.
    struct MediaThumbnail: View {
        let item: MediaItem

        @State private var image: NSImage?

        static let size = CGSize(width: 96, height: 60)

        var body: some View {
            ZStack {
                RoundedRectangle(cornerRadius: 5).fill(.black.opacity(0.55))

                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                } else {
                    Image(systemName: "photo")
                        .foregroundStyle(.white.opacity(0.5))
                }

                if item.isVideo {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(.white.opacity(0.9))
                        .shadow(radius: 2)
                }
            }
            .frame(width: Self.size.width, height: Self.size.height)
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .overlay(
                RoundedRectangle(cornerRadius: 5)
                    .strokeBorder(.white.opacity(0.3), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.4), radius: 3, y: 1)
            .contentShape(Rectangle())
            .task(id: item.id) { await load() }
        }

        private func load() async {
            let request = QLThumbnailGenerator.Request(
                fileAt: item.url,
                size: Self.size,
                scale: NSScreen.main?.backingScaleFactor ?? 2,
                representationTypes: .thumbnail)
            let thumbnail = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request)
            image = thumbnail?.nsImage
        }
    }

    /// Turtle: drives the shared Quick Look panel for the media of a surface.
    final class MediaPreview: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
        static let shared = MediaPreview()

        private var urls: [URL] = []

        /// True once there is something to preview. Surfaces use this to
        /// decide whether to take control of the Quick Look panel.
        var hasItems: Bool { !urls.isEmpty }

        /// Open the panel on `selected`, with all of `items` to step through.
        func show(_ items: [MediaItem], selecting selected: MediaItem) {
            guard let panel = QLPreviewPanel.shared() else { return }
            urls = items.map(\.url)

            // The panel takes its data source from whoever in the responder
            // chain accepts control of it, which is the focused surface. If
            // nothing does (a text field has focus, say), take it directly.
            panel.updateController()
            if panel.dataSource !== self {
                panel.dataSource = self
                panel.delegate = self
            }

            panel.reloadData()
            if let index = items.firstIndex(of: selected) {
                panel.currentPreviewItemIndex = index
            }
            if !panel.isVisible {
                panel.makeKeyAndOrderFront(nil)
            }
        }

        func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
            urls.count
        }

        func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
            guard urls.indices.contains(index) else { return nil }
            return urls[index] as NSURL
        }
    }
}
