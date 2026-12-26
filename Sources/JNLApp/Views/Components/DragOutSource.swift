import AppKit
import JNLCore
import JNLStudio
import SwiftUI
import UniformTypeIdentifiers

/// Lets a photo be dragged from its thumbnail: onto a roll or an album of the
/// sidebar, to another place in an album, or as a finished file into another
/// program. SwiftUI recognises the drag, so nothing that lies over the
/// thumbnail starts one; AppKit runs it, because the files are made only once
/// it leaves the window.
private struct DragOutSource: ViewModifier {
    @Environment(LibraryStore.self) private var store
    @Environment(ThumbnailCache.self) private var cache
    let asset: FilmAsset
    @State private var anchor = DropAnchor()
    @State private var started = false

    func body(content: Content) -> some View {
        content
            .background(AnchorView(anchor: anchor, target: .photo(asset.id)).accessibilityHidden(true))
            .overlay(alignment: PhotoDrag.shared.landsAfter(asset.id) == true ? .trailing : .leading) {
                if PhotoDrag.shared.landsAfter(asset.id) != nil {
                    Capsule()
                        .fill(AppTheme.accent)
                        .frame(width: 3)
                        .padding(.vertical, 4)
                        .offset(x: PhotoDrag.shared.landsAfter(asset.id) == true ? 6 : -6)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .simultaneousGesture(DragGesture(minimumDistance: 5)
                .onChanged { _ in
                    guard !started else { return }
                    started = true
                    guard let view = anchor.view, let event = NSApp.currentEvent, event.type == .leftMouseDragged else { return }
                    PhotoDragSession.begin(asset.id, picture: cache.images[asset.id]?.nsImage, from: view, event: event, in: store)
                }
                .onEnded { _ in started = false })
    }
}

/// A row of the sidebar that takes photos.
private struct PhotoDropRow: ViewModifier {
    let target: PhotoDrag.Target
    @State private var anchor = DropAnchor()

    func body(content: Content) -> some View {
        content
            .background {
                AnchorView(anchor: anchor, target: target).accessibilityHidden(true)
                if PhotoDrag.shared.landing == target {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(AppTheme.accent.opacity(0.28))
                        .padding(.horizontal, -6)
                        .padding(.vertical, -3)
                }
            }
    }
}

extension View {
    // jnl-feature: share.drag-out
    // jnl-feature: album.arrange-drag
    func dragsOut(_ asset: FilmAsset) -> some View { modifier(DragOutSource(asset: asset)) }

    func takesPhotos(_ target: PhotoDrag.Target) -> some View { modifier(PhotoDropRow(target: target)) }
}

@MainActor private final class DropAnchor { weak var view: NSView? }

private struct AnchorView: NSViewRepresentable {
    let anchor: DropAnchor
    let target: PhotoDrag.Target

    func makeNSView(context: Context) -> NSView {
        let view = PassiveView()
        update(view)
        return view
    }

    func updateNSView(_ view: NSView, context: Context) { update(view) }

    private func update(_ view: NSView) {
        anchor.view = view
        (view as? PassiveView)?.target = target
        PhotoDrag.shared.register(view)
    }

    final class PassiveView: NSView {
        var target: PhotoDrag.Target?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// Where a photo lands that is dragged inside JNL. AppKit hands a drag to the
/// view under the pointer, but rows of a SwiftUI list are none, so the drag
/// looks for its target itself.
@MainActor @Observable
final class PhotoDrag {
    static let shared = PhotoDrag()

    enum Target: Hashable {
        case roll(UUID), album(UUID), photo(UUID)
    }

    fileprivate(set) var landing: Target?
    private var after = false
    @ObservationIgnored private let views = NSHashTable<NSView>.weakObjects()

    fileprivate func register(_ view: NSView) { views.add(view) }

    /// The side of the photo on which the others would go. nil for all but
    /// the one next to the pointer.
    func landsAfter(_ id: UUID) -> Bool? { landing == .photo(id) ? after : nil }

    fileprivate func clear() { if landing != nil { landing = nil } }

    /// Follows the pointer and says what is under it.
    fileprivate func look(at screen: NSPoint, arranging: Bool) {
        var found: (target: Target, after: Bool)?
        for case let view as AnchorView.PassiveView in views.allObjects {
            guard let target = view.target, let window = view.window, window.isVisible, !view.isHiddenOrHasHiddenAncestor else { continue }
            let isPhoto = if case .photo = target { true } else { false }
            guard !isPhoto || arranging else { continue }
            let point = view.convert(window.convertPoint(fromScreen: screen), from: nil)
            // The gaps belong to the thumbnails, a row reaches across the list.
            var area = view.bounds.insetBy(dx: isPhoto ? -6 : 0, dy: isPhoto ? -7 : -4)
            if let list = view.enclosingScrollView {
                let visible = view.convert(list.contentView.bounds, from: list.contentView)
                guard visible.contains(point) else { continue }
                if !isPhoto { area = CGRect(x: visible.minX, y: area.minY, width: visible.width, height: area.height) }
            }
            guard area.contains(point) else { continue }
            found = (target, point.x > view.bounds.midX)
            break
        }
        if let found {
            if after != found.after { after = found.after }
            if landing != found.target { landing = found.target }
        } else { clear() }
    }

    /// Lists run on while the pointer waits at one of their ends.
    fileprivate func scroll(at screen: NSPoint) {
        var lists: [NSScrollView] = []
        for view in views.allObjects {
            guard let list = view.enclosingScrollView, list.window?.isVisible == true, !lists.contains(list) else { continue }
            lists.append(list)
        }
        for list in lists {
            guard let window = list.window, let document = list.documentView else { continue }
            let clip = list.contentView
            let point = clip.convert(window.convertPoint(fromScreen: screen), from: nil), bounds = clip.bounds
            guard bounds.contains(point) else { continue }
            func speed(_ low: CGFloat, _ high: CGFloat) -> CGFloat {
                low < 36 ? -(36 - low) / 3 : high < 36 ? (36 - high) / 3 : 0
            }
            var origin = bounds.origin
            if document.frame.width > bounds.width + 1 { origin.x += speed(point.x - bounds.minX, bounds.maxX - point.x) }
            if document.frame.height > bounds.height + 1 { origin.y += speed(point.y - bounds.minY, bounds.maxY - point.y) }
            let next = clip.constrainBoundsRect(CGRect(origin: origin, size: bounds.size)).origin
            guard next != bounds.origin else { continue }
            clip.scroll(to: next)
            list.reflectScrolledClipView(clip)
        }
    }
}

/// One drag. Files that are there already are handed over as they are, which
/// every program takes. Others are promised and made as soon as the pointer
/// leaves the windows of JNL.
@MainActor
private final class PhotoDragSession: NSObject, NSDraggingSource {
    /// Providers do not keep their delegate.
    private static var current: PhotoDragSession?
    private static let inside = NSPasteboard.PasteboardType("fun.jiguang.jnl.photos")

    private let store: LibraryStore
    private let id: UUID
    /// What could go to another program. None if it is only for JNL itself.
    private let photos: [FilmAsset]
    private let isReady: Bool
    /// Told only if somebody tries.
    private let refusal: StudioMessage?
    private var preparation: Task<[URL]?, Never>?
    private var scrolling: Task<Void, Never>?

    private init(store: LibraryStore, id: UUID, photos: [FilmAsset], isReady: Bool, refusal: StudioMessage?) {
        self.store = store
        self.id = id
        self.photos = photos
        self.isReady = isReady
        self.refusal = refusal
    }

    static func begin(_ id: UUID, picture: NSImage?, from view: NSView, event: NSEvent, in store: LibraryStore) {
        guard !store.photosDragged(from: id).isEmpty else { return }
        let refusal = store.dragOutRefusal(from: id)
        let photos = refusal == nil ? store.photosToDrag(from: id) ?? [] : []
        let ready = photos.isEmpty ? nil : store.readyDragFiles(photos)
        let session = PhotoDragSession(store: store, id: id, photos: photos, isReady: ready != nil, refusal: refusal)
        current = session
        store.noteDragOut(ready ?? [])
        var writers: [any NSPasteboardWriting] = ready?.map { $0 as NSURL } ?? store.dragOutNames(photos).map { name in
            let type = UTType(filenameExtension: (name as NSString).pathExtension) ?? .image
            let provider = NSFilePromiseProvider(fileType: type.identifier, delegate: session)
            provider.userInfo = name
            return provider
        }
        if writers.isEmpty {
            // Nothing another program knows.
            let item = NSPasteboardItem()
            item.setString(id.uuidString, forType: inside)
            writers = [item]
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
        session.scrolling = Task { [weak session] in
            while !Task.isCancelled, let session {
                PhotoDrag.shared.scroll(at: NSEvent.mouseLocation)
                session.follow(NSEvent.mouseLocation)
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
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

    private static func isInside(_ screenPoint: NSPoint) -> Bool {
        NSApp.windows.contains { $0.isVisible && $0.frame.contains(screenPoint) }
    }

    private func follow(_ screenPoint: NSPoint) {
        guard Self.isInside(screenPoint) else {
            PhotoDrag.shared.clear()
            prepare()
            return
        }
        PhotoDrag.shared.look(at: screenPoint, arranging: store.selectedPhotoAlbum != nil)
    }

    /// Makes the files, once.
    private func prepare() {
        guard preparation == nil, !isReady, !photos.isEmpty else { return }
        preparation = Task { [store, photos] in await store.dragOutFiles(photos) }
    }

    /// Always copies. Inside JNL the drag finds its own way.
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? .copy : []
    }

    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }

    func draggingSession(_ session: NSDraggingSession, movedTo screenPoint: NSPoint) {
        follow(screenPoint)
        // Taken by a roll or an album, the picture does not fly back.
        session.animatesToStartingPositionsOnCancelOrFail = PhotoDrag.shared.landing == nil
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        scrolling?.cancel()
        let dropped = !operation.isEmpty, inside = Self.isInside(screenPoint), count = photos.count
        // Escape ends the drag while the button is still down.
        let released = NSEvent.pressedMouseButtons & 1 == 0
        let landing = PhotoDrag.shared.landing
        let after = if case .photo(let photo) = landing { PhotoDrag.shared.landsAfter(photo) == true } else { false }
        PhotoDrag.shared.clear()
        if !dropped, inside {
            // Let go over JNL, nobody waits for the files.
            if let preparation {
                preparation.cancel()
                store.cancelShare()
            }
            store.endDragOut(.cancelled, count: count)
            if released { land(on: landing, after: after) }
            return
        }
        if let refusal, !dropped {
            store.endDragOut(.cancelled, count: count)
            if released { store.statusNotice = refusal }
            return
        }
        if dropped { prepare() }
        guard let preparation else { return store.endDragOut(dropped ? .dropped : .cancelled, count: count) }
        store.pauseDragOut()
        Task { [store] in
            // A program that takes files but no promises gets them next time.
            guard await preparation.value != nil else { return }
            store.endDragOut(dropped ? .dropped : .released, count: count)
        }
    }

    private func land(on target: PhotoDrag.Target?, after: Bool) {
        let dragged = store.photosDragged(from: id)
        switch target {
        case .roll(let roll): Task { [store] in await store.movePhotos(dragged, toRoll: roll) }
        case .album(let album): store.addPhotos(dragged, toAlbum: album)
        case .photo(let photo): store.arrange(dragged, at: photo, after: after)
        case nil: break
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
                guard let file = await preparedFiles()?.first(where: { $0.lastPathComponent == name }) else {
                    throw CocoaError(.userCancelled)
                }
                try FileManager.default.copyItem(at: file, to: url)
                completionHandler(nil)
            } catch {
                completionHandler(error)
            }
        }
    }

    private func preparedFiles() async -> [URL]? {
        prepare()
        return await preparation?.value
    }
}
