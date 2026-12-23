import Foundation
import JNLCore
import JNLStudio

/// Only editable fields can enter from the web. Computed analysis, matrices,
/// gain values and orientation policy always come from Studio.
struct AdjustmentPatch: Codable {
    let exposure: Double?
    let contrast: Double?
    let highlights: Double?
    let shadows: Double?
    let whites: Double?
    let blacks: Double?
    let temperature: Double?
    let tint: Double?
    let preserveSprockets: Bool?
    let borderTone: BorderTone?
    let colorGrading: ThreeWayColorGrading?
    let monochrome: MonochromeSettings?
    let neutralWhiteBalance: NeutralWhiteBalance?
    let localAdjustments: [RadialLocalAdjustment]?
    let skinProtection: Double?
    let negativeConversionMethod: NegativeConversionMethod?
    let densityCalibration: DensityCalibration?
    let straightenDegrees: Double?
    let keystoneVertical: Double?
    let keystoneHorizontal: Double?
    let crop: FrameCrop?
}

extension StudioBridge {
    func heal(_ command: HealCommand) throws {
        let s = store
        guard let asset = s.selectedAsset, asset.id == command.assetID, s.canEditHealSpots, !s.isBatchRunning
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
        guard let asset = s.selectedAsset, asset.id == command.id, s.canDevelopSelection, !s.isBatchRunning
        else { throw StudioError.invalid }
        let v = command.values
        let clear = Set(command.clear ?? [])
        guard clear.isSubset(of: ["colorLookID", "neutralWhiteBalance", "densityCalibration", "colorGrading",
                                   "crop", "localAdjustments"]) else { throw StudioError.invalid }
        if let masks = v.localAdjustments {
            guard masks.count <= RadialLocalAdjustment.maximumCount, Set(masks.map(\.id)).count == masks.count
            else { throw StudioError.invalid }
        }
        let scalars: [(AdjustmentControlSpec.ID, Double?)] = [
            (.exposure, v.exposure), (.contrast, v.contrast), (.highlights, v.highlights), (.shadows, v.shadows),
            (.whites, v.whites), (.blacks, v.blacks), (.temperature, v.temperature), (.tint, v.tint),
            (.straighten, v.straightenDegrees), (.keystoneHorizontal, v.keystoneHorizontal),
            (.keystoneVertical, v.keystoneVertical), (.skinProtection, v.skinProtection)
        ]
        s.withBridgeGesture(command.group) {
            for (key, value) in scalars { if let value { s.control(key).set(value, in: s) } }
            if let method = v.negativeConversionMethod { s.setNegativeConversionMethod(method) }
            if let value = v.preserveSprockets { s.setPreserveSprockets(value) }
            if let value = v.borderTone { s.setBorderTone(value) }
            if let mono = v.monochrome {
                s.setMonochrome(mono.isEnabled)
                s.setMonochromeFilter(mono.filter)
                s.setMonochromeToning(mono.toning)
                s.control(.filterStrength).set(mono.filterStrength, in: s)
                s.control(.toningStrength).set(mono.toningStrength, in: s)
                s.control(.paperWarmth).set(mono.paperWarmth, in: s)
            }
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
