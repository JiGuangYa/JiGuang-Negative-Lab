import Foundation
import JNLCore
import JNLStudio

/// Only editable fields can enter from the web. Computed analysis, matrices,
/// gain values and orientation policy always come from Studio.
struct AdjustmentPatch: Codable {
    let linkDevelopment: Bool?
    let presetAmount: Double?
    let pausedSections: [DevelopmentSection]?
    let exposure: Double?
    let contrast: Double?
    let highlightRollOff: Double?
    let shadowRollOff: Double?
    let highlights: Double?
    let shadows: Double?
    let whites: Double?
    let blacks: Double?
    let saturation: Double?
    let temperature: Double?
    let tint: Double?
    let preserveSprockets: Bool?
    let filmEdgeChoice: FilmEdgeChoice?
    let borderTone: BorderTone?
    let colorMixer: [MixerBand]?
    let colorGrading: ThreeWayColorGrading?
    let monochrome: MonochromeSettings?
    let toneCurve: ToneCurve?
    let chromaNoiseReduction: Double?
    let neutralWhiteBalance: NeutralWhiteBalance?
    let localAdjustments: [RadialLocalAdjustment]?
    let skinProtection: Double?
    let negativeConversionMethod: NegativeConversionMethod?
    let densityCalibration: DensityCalibration?
    let paperResponse: ColorPaperResponse?
    let straightenDegrees: Double?
    let keystoneVertical: Double?
    let keystoneHorizontal: Double?
    let crop: FrameCrop?
}

extension StudioBridge {
    /// Commands act in the order they were made although a crop waits for the
    /// photo first: Escape right after a ratio gives that ratio up, a drag
    /// right after it has that ratio, and an export right after it has the
    /// crop. Nothing waits while no crop does, and a command that takes its
    /// time holds up the next ones only until its first pause.
    func inTurn(waitingForPhoto: Bool = false, _ body: @escaping @MainActor () async throws -> Void) async throws {
        guard waitingForPhoto || commandTurn != nil else { return try await body() }
        let earlier = commandTurn?.task, ticket = UUID()
        let turn = Task {
            _ = await earlier?.value
            if waitingForPhoto { await store.awaitPreview() }
            defer { if commandTurn?.ticket == ticket { commandTurn = nil } }
            return Task.immediate { try await body() }
        }
        commandTurn = (ticket, turn)
        try await turn.value.value
    }

    func editCrop(_ command: CropCommand) throws {
        let s = store
        guard command.id == s.selectedAssetID, s.canEditCrop, !s.isPhotoHeld(framing: true) else { throw StudioError.invalid }
        // Opening the tool is where Escape goes back to, even when the engine
        // still has the previous crop open.
        if command.action == .open || ![.cancel, .ratio].contains(command.action) && s.spatialEditingMode != .crop {
            s.beginCropEditing()
        }
        switch command.action {
        case .open: break
        case .ratio: if let aspect = command.aspect { s.setCropAspect(aspect) }
        case .orientation: s.toggleCropOrientation()
        case .nudge: s.nudgeCrop(dx: command.dx ?? 0, dy: command.dy ?? 0)
        case .cancel: s.cancelCropEditing()
        case .perspective:
            guard let corners = command.corners, corners.count == 4 else { throw StudioError.invalid }
            guard s.applyPerspective(corners) else {
                throw StudioError.localized("crop.unreachable", StudioMessage("windows.crop.unreachable", "无法在校正范围内拉正，请调整四角"))
            }
        }
    }

    /// The web sends where the pointer went; the shared crop decides what that
    /// does to the frame, so both platforms feel the same.
    func dragCrop(_ command: CropDragCommand) throws {
        let s = store
        guard s.selectedAssetID == command.id, s.canEditCrop, !s.isPhotoHeld(framing: true), command.width > 0, command.height > 0
        else { throw StudioError.invalid }
        if s.spatialEditingMode != .crop { s.beginCropEditing() }
        if cropDrag?.group != command.group {
            let target: CropDragTarget = switch command.grip {
            case .move: .move
            case .straighten: .straighten
            default: .handle(CropHandle(rawValue: command.grip.rawValue)!)
            }
            cropDrag = (command.group, s.cropDrag(target, from: .init(x: command.start.x, y: command.start.y)))
        }
        guard let drag = cropDrag?.drag else { return }
        s.withBridgeGesture(command.group.uuidString) {
            s.dragCrop(drag, to: .init(x: command.point.x, y: command.point.y),
                       canvas: .init(width: command.width, height: command.height),
                       keepsShape: command.keepsShape, fromCenter: command.fromCenter)
        }
    }

    func heal(_ command: HealCommand) throws {
        let s = store
        guard let asset = s.selectedAsset, asset.id == command.assetID, s.canEditHealSpots, !s.isPhotoHeld(framing: true)
        else { throw StudioError.invalid }
        switch command.action {
        case .accept: s.acceptHealProposals()
        case .discard: s.discardHealProposals()
        case .removeDetected: s.removeHealSpots(detectedOnly: true)
        case .clear: s.removeHealSpots(detectedOnly: false)
        case .add:
            guard let spot = command.spot, !spot.points.isEmpty, spot.points.count <= HealSpot.maximumPathPoints,
                  !asset.adjustments.resolvedHealSpots.contains(where: { $0.id == spot.id }),
                  !s.pendingHealSpots.contains(where: { $0.id == spot.id }) else { throw StudioError.invalid }
            s.beginHealSpotEditing()
            s.healBrushRadius = HealSpot.clampedRadius(spot.radius)
            s.healSpotMode = spot.mode
            s.addHealSpot(points: spot.points.map { $0.clamped() }, id: spot.id)
        case .repick, .remove, .move, .source, .properties:
            guard let id = command.id, asset.adjustments.resolvedHealSpots.contains(where: { $0.id == id })
            else { throw StudioError.invalid }
            s.selectHealSpot(id)
            if command.action == .repick { s.repickSelectedHealSource() }
            else if command.action == .remove { s.removeSelectedHealSpot() }
            else if command.action == .properties {
                // Patch just the edited property. Sending a whole array back
                // could undo an asynchronous search or dust detection.
                guard let values = command.values else { throw StudioError.invalid }
                s.withBridgeGesture(command.group) {
                    if let value = values.isEnabled { s.setSelectedHealSpotEnabled(value) }
                    if let value = values.mode { s.setSelectedHealSpotMode(value) }
                    if let value = values.radius { s.setSelectedHealSpotRadius(value) }
                    if let value = values.feather { s.setSelectedHealSpotFeather(value) }
                    if let value = values.opacity { s.setSelectedHealSpotOpacity(value) }
                }
            } else {
                guard let point = command.point else { throw StudioError.invalid }
                s.withBridgeGesture(command.group) {
                    if command.action == .move { s.moveHealSpot(id, anchor: point) }
                    else { s.setHealSpotSource(id, source: point) }
                }
            }
        }
    }

    func edit(_ command: AdjustCommand) throws {
        let s = store
        guard let asset = s.selectedAsset, asset.id == command.id, s.canDevelopSelection, !s.isPhotoHeld()
        else { throw StudioError.invalid }
        let v = command.values
        let clear = Set(command.clear ?? [])
        guard clear.isSubset(of: ["colorLookID", "neutralWhiteBalance", "densityCalibration", "colorGrading",
                                   "crop", "localAdjustments", "toneCurve"]) else { throw StudioError.invalid }
        if let masks = v.localAdjustments {
            guard masks.allSatisfy({ ($0.components?.count ?? 0) <= MaskComponent.limit }),
                  masks.count <= RadialLocalAdjustment.maximumCount, Set(masks.map(\.id)).count == masks.count
            else { throw StudioError.invalid }
        }
        // The web sends what is stored, a control takes what it shows.
        let scalars: [(AdjustmentControlSpec.ID, Double?)] = [
            (.exposure, v.exposure), (.contrast, v.contrast), (.highlights, v.highlights), (.shadows, v.shadows),
            (.highlightRollOff, v.highlightRollOff), (.shadowRollOff, v.shadowRollOff),
            (.whites, v.whites), (.blacks, v.blacks), (.saturation, v.saturation), (.temperature, v.temperature), (.tint, v.tint),
            (.straighten, v.straightenDegrees), (.keystoneHorizontal, v.keystoneHorizontal),
            (.keystoneVertical, v.keystoneVertical), (.skinProtection, v.skinProtection),
            (.chromaNoiseReduction, v.chromaNoiseReduction)
        ]
        s.withBridgeGesture(command.group) {
            if let linked = v.linkDevelopment { s.linkDevelopment = linked }
            if let amount = v.presetAmount { s.setPresetAmount(amount) }
            if let sections = v.pausedSections {
                for section in DevelopmentSection.allCases where
                    sections.contains(section) != (asset.adjustments.pausedSections?.contains(section) == true) {
                    s.toggleSection(section)
                }
            }
            for (key, value) in scalars { if let value { s.control(key).set(s.control(key).shown(value), in: s) } }
            if let method = v.negativeConversionMethod { s.setNegativeConversionMethod(method) }
            if let response = v.paperResponse { s.setPaperResponse(response) }
            if let choice = v.filmEdgeChoice { s.setFilmEdgeChoice(choice) }
            else if let value = v.preserveSprockets { s.setPreserveSprockets(value) }
            if let value = v.borderTone { s.setBorderTone(value) }
            if let mono = v.monochrome {
                s.setMonochrome(mono.isEnabled)
                s.setMonochromeFilter(mono.filter)
                s.setMonochromeToning(mono.toning)
                s.control(.filterStrength).set(mono.filterStrength, in: s)
                s.control(.toningStrength).set(mono.toningStrength, in: s)
                s.control(.paperWarmth).set(mono.paperWarmth, in: s)
                s.setSplitGrade(mono.isSplitGrade)
                s.setPaperGrade(mono.shadowPaperGrade)
                if mono.isSplitGrade { s.setHighlightGrade(mono.highlightPaperGrade) }
            }
            if clear.contains("toneCurve") { s.resetToneCurve() }
            if let curve = v.toneCurve { s.setToneCurve(curve, coalescing: command.group) }
            if let bands = v.colorMixer { s.setMixer(bands) }
            if let grading = v.colorGrading {
                for range in StudioOptions.tonalRanges { s.setColorGrade(grading[range].clamped, range: range) }
            }
            if clear.contains("colorGrading") { s.resetColorGrading() }
            if clear.contains("colorLookID") { s.removeUnavailableColorLook() }
            if clear.contains("neutralWhiteBalance") { s.clearNeutralWhiteBalance() }
            if let wb = v.neutralWhiteBalance { s.setNeutralWhiteBalanceStrength(wb.strength) }
            if clear.contains("densityCalibration") { s.clearDensityCalibration() }
            if let cal = v.densityCalibration {
                let old = asset.adjustments.densityCalibration
                if !cal.hasColorChartCalibration, old?.hasColorChartCalibration == true { s.clearColorChartCalibration() }
                if cal.filmBase == nil && cal.maximumDensity == nil && (old?.filmBase != nil || old?.maximumDensity != nil) {
                    s.clearDensityCalibration()
                } else if let strength = cal.crosstalkStrength { s.setColorChartStrength(strength) }
                if (cal.whiteHeadroom ?? 1) != (old?.whiteHeadroom ?? 1) { s.control(.whiteHeadroom).set(cal.whiteHeadroom ?? 1, in: s) }
            }
            if let masks = v.localAdjustments ?? (clear.contains("localAdjustments") ? [] : nil) {
                let current = asset.adjustments.resolvedLocalAdjustments
                if masks.count == current.count + 1, let new = masks.last {
                    s.addRadialLocalAdjustment(id: new.id)
                } else {
                    s.updateAdjustment(\.localAdjustments, masks.isEmpty ? nil : masks.map(\.clamped), actionName: "径向蒙版")
                }
            }
            if clear.contains("crop") { s.resetCrop() }
            if var crop = v.crop {
                crop.rect = crop.resolvedRect(frameAspect: s.cropFrameAspect)
                s.updateAdjustment(\.crop, crop, actionName: "裁剪")
            }
        }
    }
}
