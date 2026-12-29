import Foundation
import JNLCore

package extension LibraryStore {
    /// The transient state is intentionally not persisted. A movie can only be
    /// resumed by starting a fresh deterministic export from the current roll.
    package var canStartSlideshowVideo: Bool {
        guard videoExportTask == nil, platform.videoEncoder != nil else { return false }
        let ids = videoSourceIDs
        return !ids.isEmpty && ids.allSatisfy { id in
            guard let asset = asset(withID: id) else { return false }
            return !isSourceMissing(asset) && asset.isDeveloped
        }
    }

    package var videoSourceIDs: [UUID] {
        if lightbox != nil { return lightboxPhotos.filter { asset(withID: $0) != nil } }
        return selectedAssets.map(\.id)
    }

    package func videoSourceIDs(rollID: UUID? = nil, albumID: UUID? = nil, ids: [UUID]? = nil) -> [UUID] {
        if let ids { return ids.filter { asset(withID: $0) != nil } }
        if let rollID, let roll = rolls.first(where: { $0.id == rollID }) {
            return roll.assets.filter { $0.trashedAt == nil }.map(\.id)
        }
        if let albumID {
            if let album = smartAlbums.first(where: { $0.id == albumID }) { return photos(in: album).map(\.id) }
            if let album = photoAlbums.first(where: { $0.id == albumID }) { return photos(in: album).map(\.id) }
        }
        return videoSourceIDs
    }

    package func beginSlideshowVideo(settings: SlideshowVideoSettings = .init()) {
        guard videoExportTask == nil else { return }
        let ids = videoSourceIDs
        videoExport = SlideshowVideoState(phase: .setup, count: ids.count, settings: settings)
        guard !ids.isEmpty else {
            videoExport?.phase = .failed
            videoExport?.error = SlideshowVideoError.noPhotos.localizedDescription
            return
        }
        if platform.videoEncoder == nil {
            videoExport?.phase = .failed
            videoExport?.error = SlideshowVideoError.noEncoder.localizedDescription
        }
    }

    package func startSlideshowVideo(settings: SlideshowVideoSettings? = nil, folder: URL? = nil,
                                     ids requestedIDs: [UUID]? = nil) {
        guard videoExportTask == nil else { return }
        let ids = requestedIDs ?? videoSourceIDs
        guard !ids.isEmpty else {
            videoExport = SlideshowVideoState(phase: .failed, error: SlideshowVideoError.noPhotos.localizedDescription)
            return
        }
        guard let encoder = platform.videoEncoder else {
            videoExport = SlideshowVideoState(phase: .failed, error: SlideshowVideoError.noEncoder.localizedDescription)
            return
        }
        let configuration = (settings ?? videoExport?.settings ?? .init()).normalized
        let snapshots = ids.compactMap { asset(withID: $0) }
        guard snapshots.count == ids.count else {
            videoExport = SlideshowVideoState(phase: .failed, error: SlideshowVideoError.staleInput.localizedDescription)
            return
        }
        if let missing = snapshots.first(where: isSourceMissing) {
            videoExport = SlideshowVideoState(phase: .failed,
                                              error: SlideshowVideoError.sourceMissing(missing.filename).localizedDescription,
                                              count: ids.count)
            return
        }
        let destinationFolder = folder ?? exportDestinationFolder ?? platform.defaultExportFolder
        guard let destinationFolder else {
            videoExport = SlideshowVideoState(phase: .failed, error: SlideshowVideoError.destinationUnavailable.localizedDescription)
            return
        }
        do {
            try FileManager.default.createDirectory(at: destinationFolder, withIntermediateDirectories: true)
            let name = videoStem(for: snapshots, title: configuration.title)
            let destination = uniqueVideoURL(folder: destinationFolder, stem: name, ext: configuration.outputExtension)
            let temporary = destinationFolder.appendingPathComponent(".jnl-video-" + UUID().uuidString).appendingPathExtension(configuration.outputExtension)
            let token = UUID()
            videoExportToken = token
            videoExport = SlideshowVideoState(phase: .running, count: snapshots.count, settings: configuration)
            videoExportTask = Task { [weak self] in
                guard let self else { return }
                await runSlideshowVideo(token: token, encoder: encoder, snapshots: snapshots, ids: ids,
                                        settings: configuration, destination: destination, temporary: temporary)
            }
        } catch {
            videoExport = SlideshowVideoState(phase: .failed, error: error.localizedDescription)
        }
    }

    package func cancelSlideshowVideo() {
        guard videoExportTask != nil else { return }
        videoExportTask?.cancel()
        videoExport?.phase = .cancelled
        videoExport?.error = nil
        // Clear the admission handle so a replacement can start. The token
        // keeps the old encoder from publishing state or clearing the new task.
        videoExportTask = nil
        updateActivity()
    }

    private func runSlideshowVideo(
        token: UUID, encoder: any StudioVideoEncoder, snapshots: [FilmAsset], ids: [UUID], settings: SlideshowVideoSettings,
        destination: URL, temporary: URL
    ) async {
        let (stream, continuation) = AsyncThrowingStream<SlideshowVideoFrame, Error>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let producer = Task { @MainActor [weak self] in
            guard let self else { continuation.finish(); return }
            do {
                try await produceSlideshowVideoFrames(token: token, snapshots: snapshots, ids: ids, settings: settings,
                                                      continuation: continuation)
            } catch {
                continuation.finish(throwing: error)
            }
        }
        do {
            try await encoder.encode(stream, settings: settings, to: temporary) { [weak self] progress in
                Task { @MainActor in
                    guard let self, self.videoExportToken == token else { return }
                    self.videoExport?.progress = min(1, max(0, progress))
                }
            }
            producer.cancel()
            _ = await producer.result
            try Task.checkCancellation()
            guard FileManager.default.fileExists(atPath: temporary.path),
                  let size = try? FileManager.default.attributesOfItem(atPath: temporary.path)[.size] as? NSNumber,
                  size.intValue > 64 else { throw SlideshowVideoError.invalidOutput }
            // The final move is the only operation that exposes the output.
            try FileManager.default.moveItem(at: temporary, to: destination)
            guard videoExportToken == token else { return }
            videoExport = SlideshowVideoState(phase: .completed, progress: 1, output: destination.path,
                                              count: snapshots.count, settings: settings)
        } catch is CancellationError {
            producer.cancel()
            _ = await producer.result
            try? FileManager.default.removeItem(at: temporary)
            guard videoExportToken == token else { return }
            videoExport = SlideshowVideoState(phase: .cancelled, count: snapshots.count, settings: settings)
        } catch {
            producer.cancel()
            _ = await producer.result
            try? FileManager.default.removeItem(at: temporary)
            guard videoExportToken == token else { return }
            videoExport = SlideshowVideoState(phase: .failed, error: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
        guard videoExportToken == token else { return }
        videoExportTask = nil
        videoExportToken = nil
        updateActivity()
    }

    private func produceSlideshowVideoFrames(
        token: UUID, snapshots: [FilmAsset], ids: [UUID], settings: SlideshowVideoSettings,
        continuation: AsyncThrowingStream<SlideshowVideoFrame, Error>.Continuation
    ) async throws {
        let clock = Int64(600)
        let frameDuration = max(1, Int64((Double(clock) / Double(settings.frameRate)).rounded()))
        var presentation: Int64 = 0
        let perPhoto = settings.frameCountPerPhoto
        let crossfade = settings.transitionFrameCount
        var emitted = 0
        let total = max(1, (settings.title.isEmpty ? 0 : perPhoto) + snapshots.count * perPhoto + max(0, snapshots.count - 1) * crossfade)
        func emit(_ raster: PrintRaster) async throws {
            guard !Task.isCancelled else { throw CancellationError() }
            while true {
                switch continuation.yield(.init(raster: raster, presentationTime: presentation, duration: frameDuration)) {
                case .enqueued:
                    presentation += frameDuration
                    emitted += 1
                    guard videoExportToken == token else { throw CancellationError() }
                    videoExport?.progress = Double(emitted) / Double(total)
                    return
                case .dropped:
                    // Keep one frame resident while the native writer catches
                    // up. Retrying avoids dropping timeline frames without
                    // allowing an unbounded stream buffer.
                    try await Task.sleep(for: .milliseconds(1))
                case .terminated: throw CancellationError()
                @unknown default: throw CancellationError()
                }
            }
        }
        if !settings.title.isEmpty {
            let title = titleRaster(settings.title, settings: settings)
            for _ in 0..<perPhoto { try await emit(title) }
        }
        var previous: PrintRaster?
        for (index, snapshot) in snapshots.enumerated() {
            try Task.checkCancellation()
            guard asset(withID: ids[index]) == snapshot, !isSourceMissing(snapshot) else {
                throw SlideshowVideoError.staleInput
            }
            let image = try await pipeline.page(for: snapshot, colorLook: colorLook(for: snapshot),
                                                flatFieldProfile: flatFieldProfile(for: snapshot),
                                                rollDensityReference: renderedRollDensityReference(for: snapshot),
                                                maxDimension: CGFloat(max(settings.width, settings.height)))
            let raster = try pipeline.raster(image)
            let fitted = raster.videoFitted(width: settings.width, height: settings.height)
            if let previous, crossfade > 0 {
                for n in 0..<crossfade {
                    let amount = Double(n + 1) / Double(crossfade + 1)
                    try await emit(previous.mixed(with: fitted, amount: amount))
                }
            }
            for _ in 0..<perPhoto { try await emit(fitted) }
            previous = fitted
            guard asset(withID: ids[index]) == snapshot else { throw SlideshowVideoError.staleInput }
        }
        continuation.finish()
    }

    private func titleRaster(_ title: String, settings: SlideshowVideoSettings) -> PrintRaster {
        var raster = PrintRaster(width: settings.width, height: settings.height, color: .init(red: 0.03, green: 0.03, blue: 0.03))
        if let mask = pipeline.typesetter?.mask(title, size: min(84, Double(settings.height) / 10), emphasized: true,
                                                fitting: settings.width - 160) {
            raster.draw(mask, x: max(0, (settings.width - mask.width) / 2),
                        baseline: max(mask.ascent, (settings.height + mask.height) / 2), ink: .init(red: 1, green: 1, blue: 1))
        }
        return raster
    }

    private func videoStem(for assets: [FilmAsset], title: String) -> String {
        let raw = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? (assets.first.flatMap { location(of: $0.id).map { rolls[$0.roll].name } } ?? "Slideshow") : title
        let cleaned = raw.map { "\\/:*?\"<>|".contains($0) ? "_" : $0 }
        return cleaned.isEmpty ? "Slideshow" : String(cleaned.prefix(120))
    }

    private func uniqueVideoURL(folder: URL, stem: String, ext: String) -> URL {
        var index = 0
        while true {
            let suffix = index == 0 ? "" : "-\(index + 1)"
            let url = folder.appendingPathComponent(stem + suffix).appendingPathExtension(ext)
            if !FileManager.default.fileExists(atPath: url.path) { return url }
            index += 1
        }
    }
}

private func videoEven(_ value: Int) -> Int { value % 2 == 0 ? value : value - 1 }

private extension PrintRaster {
    func videoFitted(width: Int, height: Int) -> PrintRaster {
        let targetWidth = videoEven(max(16, width)), targetHeight = videoEven(max(16, height))
        let scale = min(Double(targetWidth) / Double(self.width), Double(targetHeight) / Double(self.height))
        let fitted = scaled(to: max(1, Int((Double(self.width) * scale).rounded())),
                            max(1, Int((Double(self.height) * scale).rounded())))
        var result = PrintRaster(width: targetWidth, height: targetHeight, color: .init(red: 0, green: 0, blue: 0))
        result.draw(fitted, x: (targetWidth - fitted.width) / 2, y: (targetHeight - fitted.height) / 2)
        return result
    }

    func mixed(with other: PrintRaster, amount: Double) -> PrintRaster {
        guard width == other.width, height == other.height else { return other }
        let p = min(1, max(0, amount))
        let bytes = zip(rgba, other.rgba).map { UInt8((Double($0.0) + (Double($0.1) - Double($0.0)) * p).rounded()) }
        return PrintRaster(width: width, height: height, rgba: bytes)!
    }

}
