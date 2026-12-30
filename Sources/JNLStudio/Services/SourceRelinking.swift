import Foundation
import JNLCore

package struct SourceRelinking: Sendable {
    package struct Match: Sendable {
        package let url: URL
        package let info: OriginalFileInfo
        package let changed: Bool
    }

    package var matches: [UUID: Match] = [:]
    package var ambiguous = 0
    package var mismatched = 0
    package var incompatibleFlatField = 0
    package var unverifiable = 0
    package var missing = 0

    package var message: String { notice.text }
    var notice: StudioMessage {
        var text = StudioMessage("studio.linked", "已重新定位 %@ 张，同名无法确定 %@ 张，信息不符跳过 %@ 张", matches.count, ambiguous, mismatched)
        if incompatibleFlatField > 0 { text += StudioMessage("studio.incompatible", "，平场不兼容 %@ 张", incompatibleFlatField) }
        if unverifiable > 0 { text += StudioMessage("studio.unverified", "，无法核对 %@ 张", unverifiable) }
        if missing > 0 { text += StudioMessage("studio.missing", "，未找到 %@ 张", missing) }
        return text
    }
}

package extension StudioSourceReader {
    /// Read tags off the main actor, only for newly linked originals.
    /// With `progress` a cancelled task stops after the file at hand.
    func importSources(_ urls: [URL], progress: (@MainActor @Sendable (Int) -> Void)? = nil) async -> [FilmAsset] {
        var assets: [FilmAsset] = []
        for url in urls {
            if progress != nil, Task.isCancelled { break }
            let tags = await metadata(for: url)
            let asset = await importedAsset(url, tags: tags, id: UUID())
            assets.append(asset)
            await progress?(assets.count)
        }
        return assets
    }

    /// Reusing a verified image header still reads the latest XMP sidecar.
    internal func importedAsset(_ url: URL, tags: ImageMetadata, id: UUID) async -> FilmAsset {
        let raw = StudioGeometry.isRAW(url)
        let flag = tags.sourceOrientation
        var asset = FilmAsset(
            id: id, url: url, capturedAt: tags.capturedAt, rawSourceOrientation: raw ? .sensor : nil,
            rawEXIFOrientation: raw ? ((1...8).contains(flag) ? flag : 1) : nil,
            originalFileInfo: OriginalFileInfo(url: url, metadata: tags)
        )
        if url.pathExtension.lowercased() == "dng" { asset.dngPreviewRevision = 1 }
        if let sidecar = XMPMetadata.read(for: url) {
            asset.rating = sidecar.rating ?? asset.rating
            asset.colorLabel = Self.colorLabel(sidecar.label)
            asset.keywords = LibraryStore.cleanKeywords(sidecar.keywords)
            asset.title = sidecar.title
            asset.caption = sidecar.caption
            if let place = sidecar.place {
                var record = asset.record ?? FrameRecord()
                record.place = place
                asset.record = record
            }
        }
        return asset
    }

    private static func colorLabel(_ value: String?) -> Int {
        switch value?.lowercased() {
        case "red", "red label", "红色": 1
        case "orange", "橙色": 2
        case "yellow", "黄色": 3
        case "green", "绿色": 4
        case "blue", "蓝色": 5
        case "purple", "紫色": 6
        default: 0
        }
    }

    func metadata(for asset: FilmAsset) async -> ImageMetadata {
        await metadata(for: asset.url).oriented(for: asset)
    }
}

package extension ImageMetadata {
    /// The width of the scan by its height, before the photo's own turns.
    func scanAspect(of asset: FilmAsset) -> Double? {
        guard orientedPixelWidth > 0, orientedPixelHeight > 0 else { return nil }
        let aspect = Double(orientedPixelWidth) / Double(orientedPixelHeight)
        return FrameOrientation(asset.adjustments).quarterTurns % 2 == 1 ? 1 / aspect : aspect
    }

    func oriented(for asset: FilmAsset) -> ImageMetadata {
        var value = self
        if let crop = asset.sourceCrop?.clamped() {
            let extent = studioRect(x: 0, y: 0, width: CGFloat(value.pixelWidth), height: CGFloat(value.pixelHeight))
            if let frame = StudioGeometry.frameRect(crop, in: extent) {
                value.pixelWidth = Int(frame.size.width)
                value.pixelHeight = Int(frame.size.height)
            }
        }
        let turns = FrameOrientation(asset.adjustments).quarterTurns
        if turns % 2 == 1 {
            swap(&value.pixelWidth, &value.pixelHeight)
        }
        value.orientedPixelWidth = value.pixelWidth
        value.orientedPixelHeight = value.pixelHeight
        if asset.adjustments.geometryOrder != nil, asset.adjustments.hasGeometryCorrection {
            // What a whole scan without empty corners shows.
            var whole = asset
            whole.isConverted = false
            let size = StudioGeometry.detailPixelSize(metadata: value, asset: whole, cropped: false)
            value.pixelWidth = Int(size.width)
            value.pixelHeight = Int(size.height)
        } else if asset.adjustments.hasGeometryCorrection, value.pixelWidth > 0, value.pixelHeight > 0 {
            let scale = asset.adjustments.geometryCorrection(
                aspect: Double(value.pixelWidth) / Double(value.pixelHeight)
            ).cropScale
            value.pixelWidth = max(1, Int((Double(value.pixelWidth) * scale).rounded(.down)))
            value.pixelHeight = max(1, Int((Double(value.pixelHeight) * scale).rounded(.down)))
        }
        return value
    }
}

package extension StudioSourceReader {
    /// Read each candidate's tags once, off the main actor. Virtual frames and
    /// duplicate records share their original's decision, including a refusal.
    func relinkedSources(
        for assets: [FilmAsset], among files: [URL], flatFieldProfile: FlatFieldProfile? = nil,
        progress: (@MainActor @Sendable (String) -> Void)? = nil
    ) async -> SourceRelinking {
        let parents = Dictionary(assets.map { ($0.id, $0.url) }, uniquingKeysWith: { first, _ in first })
        let records = Dictionary(grouping: assets) { asset in
            let parent = asset.isVirtualFrame ? asset.sourceAssetID.flatMap { parents[$0] } : nil
            return (parent ?? asset.url).standardizedFileURL
        }
        let byName = Dictionary(grouping: Set(files.map(\.standardizedFileURL))) { $0.lastPathComponent.lowercased() }
        var result = SourceRelinking()
        for (name, originals) in Dictionary(grouping: records.keys, by: { $0.lastPathComponent.lowercased() }) {
            if Task.isCancelled { return result }
            let files = byName[name] ?? []
            var candidates: [RelinkCandidate] = []
            for url in files {
                if Task.isCancelled { return result }
                await progress?(url.lastPathComponent)
                let tags = await metadata(for: url)
                guard let info = OriginalFileInfo(url: url, metadata: tags) else { continue }
                candidates.append(RelinkCandidate(url: url, tags: tags, info: info))
            }
            var pairs: [RelinkPair] = []
            for original in originals {
                guard let group = records[original] else { continue }
                guard !candidates.isEmpty else {
                    if files.isEmpty { result.missing += group.count } else { result.unverifiable += group.count }
                    continue
                }
                var previous = group.compactMap(\.originalFileInfo).first
                if previous == nil, FileManager.default.fileExists(atPath: original.path) {
                    previous = OriginalFileInfo(url: original, metadata: await metadata(for: original))
                }
                let byteCount = group.lazy.compactMap { $0.originalFileInfo?.byteCount }.first ?? previous?.byteCount
                let available = (
                    time: group.contains { $0.capturedAt != nil },
                    camera: group.contains { $0.filmAnalysis?.densityStatistics?.scanSession?.camera != nil },
                    length: byteCount != nil
                )
                let count = pairs.count
                for candidate in candidates {
                    guard let evidence = candidate.evidence(for: group, previous: previous) else { continue }
                    let left = original.deletingLastPathComponent().pathComponents.reversed()
                    let right = candidate.url.deletingLastPathComponent().pathComponents.reversed()
                    let folders = zip(left, right).prefix { $0.lowercased() == $1.lowercased() }.count
                    // Rewriting metadata can change file length without changing the scan.
                    let sameLength = byteCount != nil && byteCount == candidate.info.byteCount
                    pairs.append(RelinkPair(
                        original: original, candidate: candidate, available: available,
                        score: (evidence.time, evidence.camera, folders, sameLength ? 1 : 0),
                        changed: candidate.info.differs(from: previous)
                    ))
                }
                if count == pairs.count { result.mismatched += group.count }
            }

            // Require a unique best choice in both directions. A stronger
            // subfolder match can settle a tie, enumeration order cannot.
            let eligible = Set(pairs.map(\.original))
            var matched = Set<URL>()
            while !pairs.isEmpty {
                let byOriginal = Dictionary(grouping: pairs, by: \.original)
                let byFile = Dictionary(grouping: pairs, by: \.candidate.url)
                var used = Set<URL>()
                for choices in byOriginal.values {
                    guard let pair = RelinkPair.uniqueBest(choices),
                          let competitors = byFile[pair.candidate.url],
                          RelinkPair.uniqueBest(competitors)?.original == pair.original else { continue }
                    used.insert(pair.candidate.url)
                    matched.insert(pair.original)
                    let group = records[pair.original] ?? []
                    // Keep the entire strip offline if any coordinate model fails.
                    if let profile = flatFieldProfile, profile.isEnabled, group.contains(where: { !$0.isEvenAlready }) {
                        let sources = Set(group.map { asset in
                            var source = FlatFieldSource(asset)
                            source.url = pair.candidate.url
                            return source
                        })
                        do {
                            try await validateFlatFieldProfile(profile, for: sources, materializationDimension: 96)
                        } catch ImagePipelineError.incompatibleFlatFieldReference {
                            result.incompatibleFlatField += group.count
                            continue
                        } catch {
                            result.unverifiable += group.count
                            continue
                        }
                    }
                    for asset in group {
                        result.matches[asset.id] = .init(
                            url: pair.candidate.url, info: pair.candidate.info, changed: pair.changed
                        )
                    }
                }
                guard !used.isEmpty else { break }
                pairs.removeAll { matched.contains($0.original) || used.contains($0.candidate.url) }
            }
            for original in eligible.subtracting(matched) {
                result.ambiguous += records[original]?.count ?? 0
            }
        }
        return result
    }
}

private struct RelinkPair {
    let original: URL
    let candidate: RelinkCandidate
    let available: (time: Bool, camera: Bool, length: Bool)
    let score: (Int, Int, Int, Int)
    let changed: Bool

    static func uniqueBest(_ pairs: [Self]) -> Self? {
        // One original has the same evidence for every candidate. In reverse,
        // missing analysis or older imports must not count against a photo.
        let time = pairs.allSatisfy { $0.available.time }
        let camera = pairs.allSatisfy { $0.available.camera }
        let length = pairs.allSatisfy { $0.available.length }
        func comparable(_ pair: Self) -> (Int, Int, Int, Int) {
            let score = pair.score
            return (time ? score.0 : 0, camera ? score.1 : 0, score.2, length ? score.3 : 0)
        }
        guard let score = pairs.map(comparable).max(by: <) else { return nil }
        let best = pairs.filter { comparable($0) == score }
        return best.count == 1 ? best[0] : nil
    }
}

private struct RelinkCandidate {
    let url: URL
    let tags: ImageMetadata
    let info: OriginalFileInfo

    // A conflict vetoes the pair; missing tags contribute no evidence.
    func evidence(for group: [FilmAsset], previous: OriginalFileInfo?) -> (time: Int, camera: Int)? {
        if let previous, previous.width != info.width || previous.height != info.height { return nil }
        var time = 0
        var camera = 0
        for asset in group {
            if let saved = asset.originalFileInfo, saved.width != info.width || saved.height != info.height { return nil }
            if let flag = asset.rawEXIFOrientation, flag != tags.sourceOrientation { return nil }
            if let old = asset.capturedAt, let new = tags.capturedAt {
                guard abs(old.timeIntervalSince(new)) < 1 else { return nil }
                time = 1
            }
            if let old = asset.filmAnalysis?.densityStatistics?.scanSession?.camera,
               let new = tags.densityScanSession?.camera {
                guard old == new else { return nil }
                camera = 1
            }
        }
        return (time, camera)
    }
}
