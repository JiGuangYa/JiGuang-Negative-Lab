import Foundation
import JNLCore

/// Photos on their way to an album for the browser. Never saved.
package struct WebAlbumSession: Equatable, Sendable {
    package let assetIDs: [UUID]
    /// The film and the days, as far as all photos share them.
    package let details: String
    /// Photos that are still negatives, or whose originals are offline.
    package let leftOut: Int
    package var title: String
    package var note = ""
    /// Pictures written so far. nil unless the album is being written.
    package fileprivate(set) var written: Int?
    /// The finished page.
    package fileprivate(set) var file: URL?

    package var isWriting: Bool { written != nil }
    package var fraction: Double { Double(written ?? 0) / Double(max(1, assetIDs.count)) }
}

package extension LibraryStore {
    static let webAlbumDefaultsKey = "JNLWebAlbum"

    internal static func storedWebAlbumRecipe(_ defaults: UserDefaults) -> WebAlbumRecipe {
        defaults.data(forKey: webAlbumDefaultsKey)
            .flatMap { try? JSONDecoder().decode(WebAlbumRecipe.self, from: $0).normalized } ?? WebAlbumRecipe()
    }

    var canMakeWebAlbum: Bool {
        selectedSection != .trash && !isBatchRunning && filteredAssets.contains(where: \.isDeveloped)
    }

    func canMakeWebAlbum(ofRoll id: UUID) -> Bool {
        !isBatchRunning && rolls.first { $0.id == id }?.assets.contains { $0.isDeveloped && $0.trashedAt == nil } == true
    }

    /// Several selected photos, otherwise everything the grid shows.
    func beginWebAlbum() {
        guard canMakeWebAlbum else { return }
        let selection = selectedAssetCount > 1 ? selectedAssets : []
        let isSelection = selection.contains(where: \.isDeveloped)
        beginWebAlbum(isSelection ? selection : filteredAssets, title: isSelection ? nil : selectedAlbum?.name ?? selectedPhotoAlbum?.name)
    }

    func beginWebAlbum(ofRoll id: UUID) {
        guard canMakeWebAlbum(ofRoll: id), let roll = rolls.first(where: { $0.id == id }) else { return }
        beginWebAlbum(roll.assets.filter { $0.trashedAt == nil }, title: nil)
    }

    private func beginWebAlbum(_ assets: [FilmAsset], title: String?) {
        guard webAlbum?.isWriting != true else { return }
        let ready = assets.filter { $0.isDeveloped && !isSourceMissing($0) }
        guard !ready.isEmpty else {
            alert = StudioMessage("studio.webAlbumEmpty", "原片都不在线，暂时不能制作网页相册。")
            return
        }
        finishSpatialEditing(silent: true)
        let label = contactSheetLabel(for: ready)
        webAlbum = WebAlbumSession(assetIDs: ready.map(\.id), details: label.details, leftOut: assets.count - ready.count,
                                   title: title ?? label.title)
    }

    func describeWebAlbum(title: String, note: String) {
        guard webAlbum?.isWriting == false else { return }
        let title = String(title.prefix(WebAlbumRecipe.titleLimit)), note = String(note.prefix(WebAlbumRecipe.noteLimit))
        if webAlbum?.title != title { webAlbum?.title = title }
        if webAlbum?.note != note { webAlbum?.note = note }
    }

    /// Closing the panel also gives up an album that is not finished.
    func endWebAlbum() {
        webAlbumTask?.cancel()
        webAlbum = nil
    }

    func cancelWebAlbum() { webAlbumTask?.cancel() }

    func revealWebAlbum() {
        if let file = webAlbum?.file { platform.reveal(file) }
    }

    // MARK: File

    func writeWebAlbumWithPanel() {
        guard let session = webAlbum, !session.isWriting else { return }
        let name = Self.webAlbumName(session)
        if webAlbumRecipe.packaging == .file {
            if let url = platform.choose(.webAlbum(name + ".html")).first { writeWebAlbum(to: Self.withExtension("html", url)) }
        } else if let folder = platform.choose(.exportFolder(exportDestinationFolder)).first {
            writeWebAlbum(to: folder)
        }
    }

    private static func webAlbumName(_ session: WebAlbumSession) -> String {
        let name = ExportFilenameTemplate.sanitizedComponent(session.title)
        return name.isEmpty ? "Album" : name
    }

    /// A page to write, or the folder in which the album gets its own.
    @discardableResult
    func writeWebAlbum(to url: URL) -> Task<Void, Never>? {
        guard let session = webAlbum, !session.isWriting else { return nil }
        webAlbum?.written = 0
        webAlbum?.file = nil
        let recipe = webAlbumRecipe.normalized
        let task = Task { [weak self] in
            guard let self else { return }
            // Nothing is left behind by an album that was not finished.
            var unfinished: URL?
            let start = uptime()
            do {
                let page = try await writeWebAlbum(session, recipe, to: url, unfinished: &unfinished)
                webAlbum?.written = nil
                webAlbum?.file = page
                statusNotice = StudioMessage("studio.webAlbumDone", "网页相册已保存：%@",
                                             recipe.packaging == .file ? page.lastPathComponent
                                                 : page.deletingLastPathComponent().lastPathComponent)
                finished(since: start, StudioMessage("shell.album", "网页相册已保存")) { $0.revealExport(page) }
            } catch {
                if let unfinished { try? FileManager.default.removeItem(at: unfinished) }
                webAlbum?.written = nil
                if error is CancellationError || Task.isCancelled {
                    statusNotice = StudioMessage("studio.webAlbumCancelled", "已取消网页相册")
                } else {
                    alert = StudioMessage("studio.webAlbumFailed", "网页相册没有保存：") + .failure(error)
                    finished(since: start, StudioMessage("shell.albumfailed", "网页相册没有保存"))
                }
            }
            webAlbumTask = nil
        }
        webAlbumTask = task
        return task
    }

    private func writeWebAlbum(_ session: WebAlbumSession, _ recipe: WebAlbumRecipe, to url: URL,
                               unfinished: inout URL?) async throws -> URL {
        let files = FileManager.default
        let isFolder = recipe.packaging == .folder
        let root: URL
        if isFolder {
            root = Self.newFolder(Self.webAlbumName(session), in: url)
            unfinished = root
            for name in ["photos", "overview"] {
                try files.createDirectory(at: root.appendingPathComponent(name, isDirectory: true), withIntermediateDirectories: true)
            }
        } else {
            root = url.deletingLastPathComponent()
        }
        let page = isFolder ? root.appendingPathComponent("index.html") : url
        // The page takes its name when it is complete. A long roll in one
        // file is written as it goes.
        let draft = root.appendingPathComponent(".\(UUID().uuidString).html")
        if !isFolder { unfinished = draft }
        try Data(WebAlbum.head(title: session.title.isEmpty ? Self.webAlbumName(session) : session.title, details: session.details,
                               note: session.note, style: recipe.style).utf8).write(to: draft)
        let output = try FileHandle(forWritingTo: draft)
        defer { try? output.close() }
        try output.seekToEnd()
        let stocks = Set(session.assetIDs.compactMap { location(of: $0).map { rolls[$0.roll].filmStock } })
        var count = 0
        for (index, id) in session.assetIDs.enumerated() {
            try Task.checkCancellation()
            // A photo removed meanwhile is left out like one that was never there.
            if let asset = asset(withID: id), let render = comparisonRender(nil, for: asset) {
                count += 1
                let picture = try await webPicture(render, maxDimension: recipe.longEdge, quality: 0.88)
                let digits = String(count), name = String(repeating: "0", count: max(0, 3 - digits.count)) + digits + ".jpg"
                var photo = WebAlbumPhoto(source: "", width: picture.width, height: picture.height,
                                          facts: webFacts(asset, recipe, namesFilm: stocks.count > 1))
                if recipe.captions.contains(.note) { photo.note = [asset.caption, asset.record?.note].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n") }
                if isFolder {
                    let overview = try await webPicture(render, maxDimension: WebAlbumRecipe.overviewEdge, quality: 0.82)
                    photo.source = "photos/" + name
                    photo.overview = "overview/" + name
                    try picture.data.write(to: root.appendingPathComponent(photo.source))
                    try overview.data.write(to: root.appendingPathComponent(photo.overview!))
                } else {
                    photo.source = "data:image/jpeg;base64," + picture.data.base64EncodedString()
                }
                try output.write(contentsOf: Data(WebAlbum.photo(photo, number: count).utf8))
            }
            webAlbum?.written = index + 1
        }
        try Task.checkCancellation()
        guard count > 0 else { throw ImagePipelineError.renderFailed }
        try output.write(contentsOf: Data(WebAlbum.tail.utf8))
        try output.close()
        // The panel asked before replacing this file. It steps aside until the
        // new one is in its place.
        let replaced = files.fileExists(atPath: page.path) ? root.appendingPathComponent(".\(UUID().uuidString).old") : nil
        if let replaced { try files.moveItem(at: page, to: replaced) }
        do {
            try files.moveItem(at: draft, to: page)
        } catch {
            if let replaced { try? files.moveItem(at: replaced, to: page) }
            throw error
        }
        if let replaced { try? files.removeItem(at: replaced) }
        return page
    }

    private func webPicture(_ render: ComparisonRender, maxDimension: Int,
                            quality: Double) async throws -> (data: Data, width: Int, height: Int) {
        let raster = try await contactPicture(render, maxDimension: CGFloat(maxDimension))
        let engine = exportPipeline
        let data = try await Task.detached(priority: .userInitiated) { try engine.jpeg(raster, quality: quality) }.value
        return (data, raster.width, raster.height)
    }

    /// What stands below a picture, in the order of a caption.
    private func webFacts(_ asset: FilmAsset, _ recipe: WebAlbumRecipe, namesFilm: Bool) -> [String] {
        let roll = location(of: asset.id).map { rolls[$0.roll] }
        var facts = recipe.captions.compactMap { field -> String? in
            switch field {
            case .number: frameLabel(of: asset).map { "#" + $0 }
            case .exposure: asset.record?.exposure
            case .lens: asset.record?.lens ?? roll?.filmLens
            case .place: asset.record?.place
            case .date: Self.recordedDate(asset) ?? asset.capturedAt.map(Self.contactSheetDate)
            case .filename: asset.filenameStem
            case .note: nil
            }
        }
        if let title = asset.title, !title.isEmpty { facts.insert(title, at: 0) }
        if namesFilm, let stock = roll?.filmStock { facts.insert(stock, at: recipe.captions.first == .number && !facts.isEmpty ? 1 : 0) }
        return facts.filter { !$0.isEmpty }
    }

    /// Never writes into a folder that is already there.
    internal static func newFolder(_ name: String, in parent: URL) -> URL {
        var candidate = parent.appendingPathComponent(name, isDirectory: true)
        var number = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = parent.appendingPathComponent("\(name) \(number)", isDirectory: true)
            number += 1
        }
        return candidate
    }
}
