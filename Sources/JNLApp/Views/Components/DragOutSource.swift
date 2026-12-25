import AppKit
import JNLCore
import JNLStudio
import SwiftUI
import UniformTypeIdentifiers

/// Lets the finished photo be dragged from its thumbnail into another
/// program. SwiftUI recognises the drag, so nothing that lies over the
/// thumbnail starts one; AppKit runs it, because the files are made only now.
private struct DragOutSource: ViewModifier {
    @Environment(LibraryStore.self) private var store
    @Environment(ThumbnailCache.self) private var cache
    let asset: FilmAsset
    @State private var anchor = Anchor()
    @State private var started = false

    @MainActor final class Anchor { weak var view: NSView? }

    func body(content: Content) -> some View {
        content
            .background(AnchorView(anchor: anchor).accessibilityHidden(true))
            .simultaneousGesture(DragGesture(minimumDistance: 5)
                .onChanged { _ in
                    guard !started else { return }
                    started = true
                    guard let view = anchor.view, let event = NSApp.currentEvent, event.type == .leftMouseDragged else { return }
                    PhotoDragSession.begin(asset.id, picture: cache.images[asset.id]?.nsImage, from: view, event: event, in: store)
                }
                .onEnded { _ in started = false })
    }

    private struct AnchorView: NSViewRepresentable {
        let anchor: Anchor

        func makeNSView(context: Context) -> NSView {
            let view = PassiveView()
            anchor.view = view
            return view
        }

        func updateNSView(_ view: NSView, context: Context) { anchor.view = view }
    }

    private final class PassiveView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

extension View {
    // jnl-feature: share.drag-out
    func dragsOut(_ asset: FilmAsset) -> some View { modifier(DragOutSource(asset: asset)) }
}

/// One drag. Files that are there already are handed over as they are, which
/// every program takes. Others are promised and made while the drag goes on.
@MainActor
private final class PhotoDragSession: NSObject, NSDraggingSource {
    /// Providers do not keep their delegate.
    private static var current: PhotoDragSession?

    private let store: LibraryStore
    private let count: Int
    /// nil if the files were ready from the start.
    private let preparation: Task<[URL]?, Never>?

    private init(store: LibraryStore, count: Int, preparation: Task<[URL]?, Never>?) {
        self.store = store
        self.count = count
        self.preparation = preparation
    }

    static func begin(_ id: UUID, picture: NSImage?, from view: NSView, event: NSEvent, in store: LibraryStore) {
        guard let photos = store.photosToDrag(from: id) else { return }
        let ready = store.readyDragFiles(photos), names = store.dragOutNames(photos)
        let session = PhotoDragSession(
            store: store, count: photos.count, preparation: ready == nil ? Task { await store.dragOutFiles(photos) } : nil
        )
        current = session
        store.noteDragOut(ready ?? [])
        let writers: [any NSPasteboardWriting] = ready?.map { $0 as NSURL } ?? names.map { name in
            let type = UTType(filenameExtension: (name as NSString).pathExtension) ?? .image
            let provider = NSFilePromiseProvider(fileType: type.identifier, delegate: session)
            provider.userInfo = name
            return provider
        }
        let picture = picture ?? NSImage(systemSymbolName: "photo", accessibilityDescription: nil)
        let frame = picture.map { fitted($0.size, in: view.bounds) } ?? view.bounds
        let items = writers.map { writer in
            let item = NSDraggingItem(pasteboardWriter: writer)
            item.setDraggingFrame(frame, contents: picture)
            return item
        }
        let drag = view.beginDraggingSession(with: items, event: event, source: session)
        drag.draggingFormation = .stack
        releaseButton(in: view, after: event)
    }

    private static func fitted(_ size: CGSize, in bounds: CGRect) -> CGRect {
        guard size.width > 0, size.height > 0 else { return bounds }
        let scale = min(bounds.width / size.width, bounds.height / size.height)
        let width = size.width * scale, height = size.height * scale
        return CGRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2, width: width, height: height)
    }

    /// The drag swallows the end of the click. Without one the thumbnail would
    /// stay pressed; far outside the window it selects nothing.
    private static func releaseButton(in view: NSView, after event: NSEvent) {
        let up = NSEvent.mouseEvent(
            with: .leftMouseUp, location: CGPoint(x: -10_000, y: -10_000), modifierFlags: [], timestamp: event.timestamp,
            windowNumber: event.windowNumber, context: nil, eventNumber: event.eventNumber, clickCount: 1, pressure: 0
        )
        DispatchQueue.main.async { [weak window = view.window] in
            if let up { window?.sendEvent(up) }
        }
    }

    /// Always copies, and never into JNL itself.
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? .copy : []
    }

    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        let dropped = !operation.isEmpty
        let inside = NSApp.windows.contains { $0.isVisible && $0.frame.contains(screenPoint) }
        guard let preparation else { return store.endDragOut(dropped ? .dropped : .cancelled, count: count) }
        // Let go over JNL, nobody waits for the files.
        if !dropped, inside {
            preparation.cancel()
            store.cancelShare()
            return store.endDragOut(.cancelled, count: count)
        }
        store.pauseDragOut()
        Task {
            // A program that takes files but no promises gets them next time.
            guard await preparation.value != nil else { return }
            store.endDragOut(dropped ? .dropped : .released, count: count)
        }
    }
}

extension PhotoDragSession: NSFilePromiseProviderDelegate {
    nonisolated func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        provider.userInfo as? String ?? "JNL.jpg"
    }

    nonisolated func filePromiseProvider(
        _ provider: NSFilePromiseProvider, writePromiseTo url: URL, completionHandler: @escaping @Sendable ((any Error)?) -> Void
    ) {
        let name = provider.userInfo as? String
        Task {
            do {
                guard let file = await preparation?.value?.first(where: { $0.lastPathComponent == name }) else {
                    throw CocoaError(.userCancelled)
                }
                try FileManager.default.copyItem(at: file, to: url)
                completionHandler(nil)
            } catch {
                completionHandler(error)
            }
        }
    }
}
