import Foundation
import JNLCore

// MARK: - The test strip

extension StudioCommand {
    /// Everything else puts the strip away without a change.
    var staysInTestStrip: Bool {
        switch self {
        case .testStrip, .castView, .finishEditing, .palette, .shortcuts, .guide, .settings, .photoOnly, .sidebar, .inspector, .filmstrip,
             .secondDisplay, .secondDisplayOn, .secondDisplayContent, .secondDisplayLock: true
        default: false
        }
    }
}

/// Nothing is written to the photo before the strip is closed with a choice.
package struct TestStripState: Codable, Equatable, Sendable {
    package let assetID: UUID
    package var page: TestStripPage
    package var step: TestStripStep
    /// The pages that change something in this photo.
    package let pages: [TestStripPage]
    /// The setting in the middle.
    package var values: TestStripValues
    package var focus = 4
    package var isChanged = false
    package var cells: [TestStripCell]

    init(assetID: UUID, page: TestStripPage, step: TestStripStep, pages: [TestStripPage], values: TestStripValues) {
        self.assetID = assetID
        self.page = page
        self.step = step
        self.pages = pages
        self.values = values
        cells = values.cells(page, step)
    }
}

package extension FilmAdjustments {
    /// A page whose group is paused, or colour on a black-and-white photo,
    /// would show nine equal pictures.
    var testStripPages: [TestStripPage] {
        TestStripPage.allCases.filter { page in
            switch page {
            case .color: activeMonochrome == nil && pausedSections?.contains(.whiteBalance) != true
            case .tone: pausedSections?.contains(.tone) != true
            }
        }
    }
}

package extension LibraryStore {
    /// Rendered well enough for a third of the stage.
    nonisolated static let testStripDimension: CGFloat = 720
    nonisolated static let testStripMemory = 36

    var canOpenTestStrip: Bool {
        canFineTune && selectedAsset?.adjustments.testStripPages.isEmpty == false
    }

    func openTestStrip() {
        guard canOpenTestStrip, let asset = selectedAsset else { return }
        let pages = asset.adjustments.testStripPages
        finishSpatialEditing(silent: true)
        isEditingFilmAperture = false
        if isShowingOriginal {
            isShowingOriginal = false
            schedulePreviewRender()
        }
        endComparison()
        testStrip = TestStripState(
            assetID: asset.id, page: pages.contains(testStripPage) ? testStripPage : pages[0], step: testStripStep,
            pages: pages, values: TestStripValues(asset.adjustments)
        )
    }

    /// Leaves the photo as it was.
    func cancelTestStrip() {
        guard testStrip != nil else { return }
        testStrip = nil
        testStripImages = []
        let engine = pipeline
        Task { await engine.releaseVariants() }
    }

    /// The setting in the middle goes to the photo, in one undo step.
    func finishTestStrip() {
        guard let strip = testStrip else { return }
        cancelTestStrip()
        guard strip.assetID == selectedAssetID, canFineTune, let current = selectedAsset?.adjustments,
              TestStripValues(current) != strip.values, registerUndo("试条", changing: photoInView) else { return }
        mutateSelectedAsset { asset in
            strip.values.apply(to: &asset.adjustments)
            asset.isEdited = true
        }
        syncActiveDevelopmentPreset()
        schedulePreviewRender()
    }

    /// The chosen cell becomes the middle of the next strip.
    func takeTestStripCell(_ index: Int) {
        guard var strip = testStrip, strip.cells.indices.contains(index) else { return }
        let cell = strip.cells[index]
        guard cell.isAvailable else { return }
        strip.focus = 4
        if cell.values != strip.values {
            strip.values = cell.values
            strip.isChanged = selectedAsset.map { TestStripValues($0.adjustments) != cell.values } ?? false
            strip.cells = cell.values.cells(strip.page, strip.step)
        }
        testStrip = strip
    }

    func focusTestStripCell(_ index: Int) {
        guard testStrip?.cells.indices.contains(index) == true else { return }
        testStrip?.focus = index
    }

    func moveTestStripFocus(dx: Int, dy: Int) {
        guard let focus = testStrip?.focus else { return }
        let column = min(2, max(0, focus % 3 + dx)), row = min(2, max(0, focus / 3 + dy))
        testStrip?.focus = row * 3 + column
    }

    func setTestStrip(page: TestStripPage? = nil, step: TestStripStep? = nil) {
        guard var strip = testStrip else { return }
        if let page, strip.pages.contains(page) {
            strip.page = page
            testStripPage = page
        }
        if let step {
            strip.step = step
            testStripStep = step
        }
        strip.focus = 4
        strip.cells = strip.values.cells(strip.page, strip.step)
        testStrip = strip
    }

    /// A picture that comes too late for the strip on screen is thrown away.
    func testStripImage(_ values: TestStripValues) async throws -> StudioImage {
        guard let strip = testStrip, strip.cells.contains(where: { $0.values == values }),
              var asset = selectedAsset, asset.id == strip.assetID else { throw CancellationError() }
        values.apply(to: &asset.adjustments)
        asset.snapshots = nil
        let key = thumbnailFingerprint(for: asset)
        if let known = testStripImages.first(where: { $0.key == key }) { return known.image }
        let image = try await pipeline.mounting(filmEdge(around: asset)) {
            try await variantImage(of: asset, maxDimension: Self.testStripDimension)
        }
        try Task.checkCancellation()
        guard testStrip?.assetID == strip.assetID, testStrip?.cells.contains(where: { $0.values == values }) == true
        else { throw CancellationError() }
        if testStripImages.count >= Self.testStripMemory { testStripImages.removeFirst() }
        testStripImages.append((key, image))
        return image
    }

    /// Another development of the photo in view. The engine keeps its scan, so
    /// that several of them need not read the file again and again.
    internal func variantImage(of asset: FilmAsset, maxDimension: CGFloat) async throws -> StudioImage {
        try await pipeline.variant(
            for: asset, colorLook: colorLook(for: asset), flatFieldProfile: flatFieldProfile(for: asset),
            rollDensityReference: renderedRollDensityReference(for: asset),
            sourceDimension: PreviewQuality.current(in: platform.defaults).maxDimension, maxDimension: maxDimension
        )
    }

    /// The strip takes every key; nothing happens behind it.
    internal func routeTestStripKey(_ key: String, repeating: Bool, adjustable: Bool) -> Bool {
        guard let strip = testStrip else { return false }
        let arrows = ["left": (-1, 0), "right": (1, 0), "up": (0, -1), "down": (0, 1)]
        if let (dx, dy) = arrows[key] {
            guard !adjustable else { return false }
            moveTestStripFocus(dx: dx, dy: dy)
            return true
        }
        guard !repeating else { return true }
        switch key {
        case "escape": cancelTestStrip()
        case "return": if strip.focus == 4 { finishTestStrip() } else { takeTestStripCell(strip.focus) }
        case "space": takeTestStripCell(strip.focus)
        case _ where workspaceShortcuts.contains { $0.command == .testStrip && $0.key == key }: finishTestStrip()
        case _ where workspaceShortcuts.contains { $0.command == .castView && $0.key == key }:
            holdCastView(key)
            perform(.castView, source: .keyboard)
        default: return workspaceShortcuts.contains { $0.key == key }
        }
        return true
    }
}
