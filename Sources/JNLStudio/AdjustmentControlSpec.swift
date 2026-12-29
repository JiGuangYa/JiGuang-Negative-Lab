import Foundation
import JNLCore

/// A resolved inspector control. A nil step is a continuous slider, matching
/// SwiftUI. Optional paths identify settings owned by the roll, store or
/// analysis rather than FilmAdjustments. Collection paths refer to the active
/// entry. Use set/reset to preserve undo, legacy tone and sampling semantics.
package struct AdjustmentControlSpec: Identifiable {
    package enum ID: String, CaseIterable, Sendable {
        case chartStrength, straighten, keystoneVertical, keystoneHorizontal, exposure
        case contrast, highlights, shadows, whites, blacks, saturation, highlightRollOff, shadowRollOff
        case temperature, tint, gradeHue, gradeAmount, neutralStrength
        case centerX, centerY, radiusX, radiusY, maskFeather
        case localExposure, localContrast, localSaturation, localTemperature, localTint
        case brushRadius, dustSensitivity, chromaNoiseReduction, spotRadius, spotFeather, spotOpacity
        case skinProtection, insetLeft, insetTop, insetRight, insetBottom
        case negativeMethod, stock, preset, gradeRange, colorWheel
        case lut, maskEnabled, brushMode, spotMode, spotEnabled
        case ratio, sprockets, border, flatField, rating
        case label, favorite
        case monochrome, filter, filterStrength, toning, toningStrength, paperWarmth
        case paperGrade, splitGrade, highlightGrade, shadowGrade
        case toneCurve, whiteHeadroom
    }

    package enum Section: String, Sendable {
        case conversion, calibration, stock, preset, tone, whiteBalance, grading, lut, skin, monochrome, curve
        case neutralBalance, mask, localTone, dust, aperture, geometry, crop, border, flatField, marks
    }
    package enum Kind: String, Sendable { case slider, toggle, picker, wheel, curve }
    package enum Format: String, Sendable {
        case none, percent, fraction, signedDecimal, exposureEV, signedDegrees, degrees
        case signedInteger, scaled, signedScaled, logRadius, factor
        /// The value counts the filters of `PaperGrade.all` from the softest.
        case paperGrade

        package func display(_ value: Double, shortSide: Int = 0) -> String {
            switch self {
            case .none: return ""
            case .factor: return String(format: "%.2f×", value)
            case .percent: return String(format: "%.0f%%", value)
            case .fraction: return String(format: "%.1f%%", value * 100)
            case .signedDecimal: return String(format: "%+.2f", value)
            case .exposureEV: return String(format: "%+.2f EV", value)
            case .signedDegrees: return String(format: "%+.1f°", value)
            case .degrees: return String(format: "%.0f°", value)
            case .signedInteger: return String(format: "%+.0f", value)
            case .scaled: return String(format: "%.0f", value * 100)
            case .signedScaled: return String(format: "%+.0f", value * 100)
            case .paperGrade: return PaperGrade.label(PaperGrade.all[min(PaperGrade.all.count - 1, max(0, Int(value.rounded())))])
            case .logRadius:
                let radius = exp(value)
                guard shortSide > 0 else { return String(format: "%.1f%%", radius * 100) }
                return "≈ \(max(1, Int((radius * Double(shortSide)).rounded()))) px"
            }
        }

        /// The number of the label alone, to type over in a field.
        package func entry(_ value: Double, shortSide: Int = 0) -> String {
            if self == .paperGrade {
                let grade = PaperGrade.all[min(PaperGrade.all.count - 1, max(0, Int(value.rounded())))]
                return grade < 0 ? "00" : grade == grade.rounded() ? String(Int(grade)) : String(grade)
            }
            let number = display(value, shortSide: shortSide).filter { "0123456789.-".contains($0) }
            return Double(number) == 0 ? "0" : number
        }

        /// What a typed number means in the unit the label shows. Accepts the
        /// unit, a plus sign, a decimal comma and full-width digits.
        package func value(typed text: String, shortSide: Int = 0) -> Double? {
            let plain = String(String.UnicodeScalarView(text.unicodeScalars.map { scalar in
                // A Chinese input method types full-width digits and signs.
                0xFF01...0xFF5E ~= scalar.value ? Unicode.Scalar(scalar.value - 0xFEE0) ?? scalar : scalar
            })).replacingOccurrences(of: "−", with: "-").replacingOccurrences(of: ",", with: ".")
                .replacingOccurrences(of: "。", with: ".")
            if self == .paperGrade {
                let halves = plain.replacingOccurrences(of: "½", with: ".5").filter { "0123456789.".contains($0) }
                return halves == "00" ? 0 : Double(halves).map { Double(PaperGrade.index(of: $0)) }
            }
            guard let number = Double(plain.filter { "0123456789.-".contains($0) }) else { return nil }
            switch self {
            case .none: return nil
            case .percent, .factor, .signedDecimal, .exposureEV, .signedDegrees, .degrees, .signedInteger: return number
            case .fraction, .scaled, .signedScaled: return number / 100
            case .paperGrade: return nil
            case .logRadius:
                guard number > 0 else { return nil }
                return log(number / (shortSide > 0 ? Double(shortSide) : 100))
            }
        }

        /// One press of the up or down key: the last digit the label shows.
        fileprivate var increment: Double {
            switch self {
            case .none: 0
            case .percent, .degrees, .signedInteger, .paperGrade: 1
            case .signedDegrees: 0.1
            case .fraction: 0.001
            case .signedDecimal, .exposureEV, .scaled, .signedScaled, .factor: 0.01
            case .logRadius: 0.05
            }
        }
    }

    package let id: ID
    package let tab: InspectorTab
    package let section: Section
    package let title: String
    var editAction: EditAction { .init(titleKey, fallback: title) }
    package var titleKey: String {
        if id == .localExposure, format == .signedDecimal { return "inspector.localExposureLegacy" }
        return "inspector." + id.rawValue
    }
    package let kind: Kind
    package let keyPath: PartialKeyPath<FilmAdjustments>?
    package let range: ClosedRange<Double>?
    package let step: Double?
    package let defaultValue: Double?
    package let format: Format
    package var resetsOnDoubleClick: Bool { defaultValue != nil }

    package var sliderRange: ClosedRange<Double> {
        guard let range else { preconditionFailure("Control \(id) is not a slider") }
        return range
    }

    fileprivate init(_ id: ID, _ tab: InspectorTab, _ section: Section, _ title: String,
                     _ kind: Kind, _ keyPath: PartialKeyPath<FilmAdjustments>?,
                     range: ClosedRange<Double>? = nil, step: Double? = nil,
                     defaultValue: Double? = nil, format: Format = .none) {
        self.id = id
        self.tab = tab
        self.section = section
        self.title = L10n.text(title)
        self.kind = kind
        self.keyPath = keyPath
        self.range = range
        self.step = step
        self.defaultValue = defaultValue
        self.format = format
    }

    /// Stored the other way round than it is shown, see WhiteBalanceScale.
    package var isReversed: Bool { id == .temperature || id == .tint }

    /// What the slider shows for a stored value, and what is stored for a shown
    /// one. Every other value of this type is a shown one.
    package func shown(_ stored: Double) -> Double { isReversed ? WhiteBalanceScale.flipped(stored) : stored }

    package func isModified(_ value: Double) -> Bool {
        guard let defaultValue else { return false }
        return abs(value - defaultValue) > 0.0001
    }

    /// The value some key presses further; colour temperature moves by 10 K.
    package func stepped(_ value: Double, by count: Double) -> Double {
        let step = step ?? format.increment * (id == .temperature ? 10 : 1)
        return min(sliderRange.upperBound, max(sliderRange.lowerBound, value + count * step))
    }

    @MainActor package func isEnabled(in store: LibraryStore) -> Bool {
        guard store.selectedAsset != nil, tab == .info || !store.inspectorEditingDisabled else { return false }
        return switch id {
        case .chartStrength: store.selectedAsset?.adjustments.densityCalibration?.hasColorChartCalibration == true
        case .neutralStrength: store.selectedAsset?.adjustments.neutralWhiteBalance != nil
        case .whiteHeadroom: store.selectedAsset.map(store.isBalanceable) == true
        case .centerX, .centerY, .radiusX, .radiusY, .maskFeather, .maskEnabled,
             .localExposure, .localContrast, .localSaturation, .localTemperature, .localTint:
            store.selectedLocalAdjustment != nil
        case .spotRadius, .spotFeather, .spotOpacity, .spotMode, .spotEnabled: store.selectedHealSpot != nil
        case .insetLeft, .insetTop, .insetRight, .insetBottom: store.isEditingFilmAperture
        case .negativeMethod: !store.isRendering
        case .stock: store.selectedAssetRoll != nil && !store.isBatchRunning
        case .ratio: store.canEditCrop
        case .flatField: store.activeFlatFieldProfile?.isValid == true && !store.isBatchRunning
        case .filter, .toning, .paperWarmth, .splitGrade: store.monochromeSettings.isEnabled
        case .saturation: !store.monochromeSettings.isEnabled
        case .filterStrength: store.monochromeSettings.isEnabled && store.monochromeSettings.filter != .none
        case .paperGrade: store.monochromeSettings.isEnabled && !store.monochromeSettings.isSplitGrade
        case .highlightGrade, .shadowGrade: store.monochromeSettings.isEnabled && store.monochromeSettings.isSplitGrade
        case .toningStrength: store.monochromeSettings.isEnabled && store.monochromeSettings.toning != .none
        case .rating, .label, .favorite: store.selectedSection != .trash
        default: true
        }
    }

    @MainActor package func reset(in store: LibraryStore) {
        guard isEnabled(in: store), let defaultValue else { return }
        if id == .localExposure { store.resetLocalExposure() }
        else { set(defaultValue, in: store) }
    }

    @MainActor package func set(_ value: Double, in store: LibraryStore) {
        guard value.isFinite, let range, isEnabled(in: store) else { return }
        let value = min(range.upperBound, max(range.lowerBound, value))
        switch id {
        case .chartStrength: store.setColorChartStrength(value / 100)
        case .whiteHeadroom: store.setWhiteHeadroom(value)
        case .straighten: store.setStraighten(value)
        case .keystoneVertical: store.setKeystoneVertical(value)
        case .keystoneHorizontal: store.setKeystoneHorizontal(value)
        case .exposure: store.setExposure(value)
        case .contrast: store.setContrast(value)
        case .highlights: store.setHighlights(value)
        case .shadows: store.setShadows(value)
        case .whites: store.setWhites(value)
        case .blacks: store.setBlacks(value)
        case .saturation: store.setSaturation(value)
        case .highlightRollOff: store.updateAdjustment(\.highlightRollOff, value == 0 ? nil : value, actionName: editAction)
        case .shadowRollOff: store.updateAdjustment(\.shadowRollOff, value == 0 ? nil : value, actionName: editAction)
        case .temperature: store.setTemperature(shown(value))
        case .tint: store.setTint(shown(value))
        case .gradeHue: store.setColorGradeHue(value, range: store.activeColorGradeRange)
        case .gradeAmount: store.setColorGradeAmount(value, range: store.activeColorGradeRange)
        case .neutralStrength: store.setNeutralWhiteBalanceStrength(value)
        case .centerX: store.setLocalMaskCenterX(value)
        case .centerY: store.setLocalMaskCenterY(value)
        case .radiusX: store.setLocalMaskRadiusX(value)
        case .radiusY: store.setLocalMaskRadiusY(value)
        case .maskFeather: store.setLocalMaskFeather(value)
        case .localExposure: store.setLocalExposure(value)
        case .localContrast: store.setLocalContrast(value)
        case .localSaturation: store.setLocalSaturation(value)
        case .localTemperature: store.setLocalTemperature(value)
        case .localTint: store.setLocalTint(value)
        case .brushRadius: store.healBrushRadius = HealSpot.clampedRadius(exp(value))
        case .dustSensitivity: store.dustDetectionSensitivity = value
        case .chromaNoiseReduction:
            store.updateAdjustment(\.chromaNoiseReduction, value == 0 ? nil : value, actionName: editAction)
        case .spotRadius: store.setSelectedHealSpotRadius(exp(value))
        case .spotFeather: store.setSelectedHealSpotFeather(value)
        case .spotOpacity: store.setSelectedHealSpotOpacity(value)
        case .skinProtection: store.setSkinProtection(value)
        case .filterStrength: store.setMonochromeFilterStrength(value)
        case .toningStrength: store.setMonochromeToningStrength(value)
        case .paperWarmth: store.setPaperWarmth(value)
        case .paperGrade, .shadowGrade: store.setPaperGrade(PaperGrade.all[Int(value.rounded())])
        case .highlightGrade: store.setHighlightGrade(PaperGrade.all[Int(value.rounded())])
        case .insetLeft: store.setManualApertureLeft(value)
        case .insetTop: store.setManualApertureTop(value)
        case .insetRight: store.setManualApertureRight(value)
        case .insetBottom: store.setManualApertureBottom(value)
        default: preconditionFailure("Missing slider binding for \(id)")
        }
    }
}

package extension LibraryStore {
    var adjustmentControls: [AdjustmentControlSpec] {
        AdjustmentControlSpec.ID.allCases.map { control($0) }
    }

    func control(_ id: AdjustmentControlSpec.ID, insets supplied: FilmApertureInsets? = nil) -> AdjustmentControlSpec {
        // A slide starts from the scan as it is, a negative from a light print.
        let start: FilmAdjustments = selectedAsset?.isSlide == true ? .neutral : FilmAdjustments()
        // Evaluate dynamic ranges only for the control that depends on them.
        var straightenLimit: Double {
            let angle = selectedAsset?.adjustments.resolvedStraightenDegrees ?? 0
            return max(15, (abs(angle) / 5).rounded(.up) * 5)
        }
        var tone: LocalToneAdjustment { selectedLocalAdjustment?.tone ?? LocalToneAdjustment() }
        var linear: Bool { tone.resolvedExposureModel == .linearV1 }
        var insets: FilmApertureInsets {
            supplied ?? shownApertureInsets ?? FilmApertureInsets(left: 0, top: 0, right: 0, bottom: 0)
        }
        switch id {
        case .chartStrength:
            return .init(.chartStrength, .develop, .calibration, "校准强度", .slider, \FilmAdjustments.densityCalibration,
                range: 0...100, defaultValue: 100, format: .percent)
        case .whiteHeadroom:
            return .init(id, .develop, .calibration, "白点余量", .slider, \FilmAdjustments.densityCalibration,
                         range: DensityCalibration.headroomRange, defaultValue: 1, format: .factor)
        case .straighten:
            return .init(.straighten, .frame, .geometry, "拉直", .slider, \FilmAdjustments.straightenDegrees,
                range: -straightenLimit...straightenLimit, defaultValue: 0, format: .signedDegrees)
        case .keystoneVertical:
            return .init(.keystoneVertical, .frame, .geometry, "垂直梯形", .slider, \FilmAdjustments.keystoneVertical,
                range: -1...1, defaultValue: 0, format: .signedScaled)
        case .keystoneHorizontal:
            return .init(.keystoneHorizontal, .frame, .geometry, "水平梯形", .slider, \FilmAdjustments.keystoneHorizontal,
                range: -1...1, defaultValue: 0, format: .signedScaled)
        case .exposure:
            return .init(.exposure, .develop, .tone, "曝光", .slider, \FilmAdjustments.exposure,
                range: -2...2, defaultValue: start.exposure, format: .signedDecimal)
        case .contrast:
            return .init(.contrast, .develop, .tone, "对比度", .slider, \FilmAdjustments.contrast,
                range: -0.5...0.5, defaultValue: start.contrast, format: .signedScaled)
        case .highlights:
            return .init(.highlights, .develop, .tone, "高光", .slider, \FilmAdjustments.highlights,
                range: -1...1, defaultValue: start.highlights, format: .signedScaled)
        case .shadows:
            return .init(.shadows, .develop, .tone, "阴影", .slider, \FilmAdjustments.shadows,
                range: -1...1, defaultValue: start.shadows, format: .signedScaled)
        case .whites:
            return .init(.whites, .develop, .tone, "白色色阶", .slider, \FilmAdjustments.whites,
                range: -1...1, defaultValue: start.whites, format: .signedScaled)
        case .blacks:
            return .init(.blacks, .develop, .tone, "黑色色阶", .slider, \FilmAdjustments.blacks,
                range: -1...1, defaultValue: start.blacks, format: .signedScaled)
        case .saturation:
            return .init(.saturation, .develop, .tone, "饱和度", .slider, \FilmAdjustments.saturation,
                range: -1...1, defaultValue: start.saturation, format: .signedScaled)
        case .highlightRollOff:
            return .init(id, .develop, .tone, "高光过渡", .slider, \FilmAdjustments.highlightRollOff,
                         range: 0...1, defaultValue: 0, format: .scaled)
        case .shadowRollOff:
            return .init(id, .develop, .tone, "阴影过渡", .slider, \FilmAdjustments.shadowRollOff,
                         range: 0...1, defaultValue: 0, format: .scaled)
        case .temperature:
            return .init(.temperature, .develop, .whiteBalance, "色温", .slider, \FilmAdjustments.temperature,
                range: -2_000...2_000, defaultValue: WhiteBalanceScale.flipped(start.temperature), format: .signedInteger)
        case .tint:
            return .init(.tint, .develop, .whiteBalance, "色调", .slider, \FilmAdjustments.tint,
                range: -100...100, defaultValue: WhiteBalanceScale.flipped(start.tint), format: .signedInteger)
        case .gradeHue:
            return .init(.gradeHue, .color, .grading, "色相", .slider, \FilmAdjustments.colorGrading,
                range: 0...360, defaultValue: nil, format: .degrees)
        case .gradeAmount:
            return .init(.gradeAmount, .color, .grading, "强度", .slider, \FilmAdjustments.colorGrading,
                range: 0...1, defaultValue: 0, format: .scaled)
        case .neutralStrength:
            return .init(.neutralStrength, .local, .neutralBalance, "校正强度", .slider, \FilmAdjustments.neutralWhiteBalance,
                range: 0...1, defaultValue: 1, format: .scaled)
        case .centerX:
            return .init(.centerX, .local, .mask, "中心 X", .slider, \FilmAdjustments.localAdjustments,
                range: 0...1, defaultValue: nil, format: .scaled)
        case .centerY:
            return .init(.centerY, .local, .mask, "中心 Y", .slider, \FilmAdjustments.localAdjustments,
                range: 0...1, defaultValue: nil, format: .scaled)
        case .radiusX:
            return .init(.radiusX, .local, .mask, "横向半径", .slider, \FilmAdjustments.localAdjustments,
                range: 0.015...1, defaultValue: nil, format: .scaled)
        case .radiusY:
            return .init(.radiusY, .local, .mask, "纵向半径", .slider, \FilmAdjustments.localAdjustments,
                range: 0.015...1, defaultValue: nil, format: .scaled)
        case .maskFeather:
            return .init(.maskFeather, .local, .mask, "羽化", .slider, \FilmAdjustments.localAdjustments,
                range: 0...1, defaultValue: RadialMask().feather, format: .scaled)
        case .localExposure:
            return .init(.localExposure, .local, .localTone, linear ? "曝光" : "曝光（旧版）", .slider, \FilmAdjustments.localAdjustments,
                range: tone.exposureRange, defaultValue: LocalToneAdjustment().exposure, format: linear ? .exposureEV : .signedDecimal)
        case .localContrast:
            return .init(.localContrast, .local, .localTone, "对比度", .slider, \FilmAdjustments.localAdjustments,
                range: -1...1, defaultValue: LocalToneAdjustment().contrast, format: .signedScaled)
        case .localSaturation:
            return .init(.localSaturation, .local, .localTone, "饱和度", .slider, \FilmAdjustments.localAdjustments,
                range: -1...1, defaultValue: LocalToneAdjustment().saturation, format: .signedScaled)
        case .localTemperature:
            return .init(.localTemperature, .local, .localTone, "冷暖", .slider, \FilmAdjustments.localAdjustments,
                range: -1...1, defaultValue: LocalToneAdjustment().temperature, format: .signedScaled)
        case .localTint:
            return .init(.localTint, .local, .localTone, "绿 / 洋红", .slider, \FilmAdjustments.localAdjustments,
                range: -1...1, defaultValue: LocalToneAdjustment().tint, format: .signedScaled)
        case .brushRadius:
            return .init(.brushRadius, .local, .dust, "画笔大小", .slider, nil,
                range: log(0.001)...log(0.08), defaultValue: log(HealSpot.defaultRadius), format: .logRadius)
        case .dustSensitivity:
            return .init(.dustSensitivity, .local, .dust, "检测灵敏度", .slider, nil,
                range: 0...1, defaultValue: 0, format: .scaled)
        case .chromaNoiseReduction:
            return .init(.chromaNoiseReduction, .local, .dust, "彩噪抑制", .slider, \FilmAdjustments.chromaNoiseReduction,
                range: 0...1, defaultValue: 0, format: .scaled)
        case .spotRadius:
            return .init(.spotRadius, .local, .dust, "半径", .slider, \FilmAdjustments.healSpots,
                range: log(HealSpot.minimumRadius)...log(HealSpot.maximumRadius), defaultValue: nil, format: .logRadius)
        case .spotFeather:
            return .init(.spotFeather, .local, .dust, "羽化", .slider, \FilmAdjustments.healSpots,
                range: 0...1, defaultValue: HealSpot.defaultFeather, format: .scaled)
        case .spotOpacity:
            return .init(.spotOpacity, .local, .dust, "不透明度", .slider, \FilmAdjustments.healSpots,
                range: 0...1, defaultValue: 1, format: .scaled)
        case .skinProtection:
            return .init(.skinProtection, .color, .skin, "自动肤色保护", .slider, \FilmAdjustments.skinProtection,
                range: 0...1, defaultValue: 0, format: .scaled)
        case .insetLeft:
            return .init(.insetLeft, .frame, .aperture, "左边", .slider, nil,
                range: 0...max(0.001, insets.left, 1 - insets.right - FilmApertureInsets.minimumExtent), defaultValue: nil, format: .fraction)
        case .insetTop:
            return .init(.insetTop, .frame, .aperture, "上边", .slider, nil,
                range: 0...max(0.001, insets.top, 1 - insets.bottom - FilmApertureInsets.minimumExtent), defaultValue: nil, format: .fraction)
        case .insetRight:
            return .init(.insetRight, .frame, .aperture, "右边", .slider, nil,
                range: 0...max(0.001, insets.right, 1 - insets.left - FilmApertureInsets.minimumExtent), defaultValue: nil, format: .fraction)
        case .insetBottom:
            return .init(.insetBottom, .frame, .aperture, "下边", .slider, nil,
                range: 0...max(0.001, insets.bottom, 1 - insets.top - FilmApertureInsets.minimumExtent), defaultValue: nil, format: .fraction)
        case .negativeMethod:
            return .init(.negativeMethod, .develop, .conversion, "显影方法", .picker, \FilmAdjustments.negativeConversionMethod)
        case .stock:
            return .init(.stock, .develop, .stock, "胶片型号", .picker, nil)
        case .preset:
            return .init(.preset, .develop, .preset, "显影预设", .picker, nil)
        case .gradeRange:
            return .init(.gradeRange, .color, .grading, "三向调色精调范围", .picker, \FilmAdjustments.colorGrading)
        case .colorWheel:
            return .init(.colorWheel, .color, .grading, "三向调色", .wheel, \FilmAdjustments.colorGrading)
        case .lut:
            return .init(.lut, .color, .lut, "3D LUT", .picker, \FilmAdjustments.colorLookID)
        case .maskEnabled:
            return .init(.maskEnabled, .local, .mask, "启用当前蒙版", .toggle, \FilmAdjustments.localAdjustments)
        case .brushMode:
            return .init(.brushMode, .local, .dust, "新除尘点", .picker, nil)
        case .spotMode:
            return .init(.spotMode, .local, .dust, "方式", .picker, \FilmAdjustments.healSpots)
        case .spotEnabled:
            return .init(.spotEnabled, .local, .dust, "应用此除尘点", .toggle, \FilmAdjustments.healSpots)
        case .ratio:
            return .init(.ratio, .frame, .crop, "裁剪比例", .picker, \FilmAdjustments.crop)
        case .sprockets:
            return .init(.sprockets, .frame, .border, "片边", .toggle, \FilmAdjustments.preserveSprockets)
        case .border:
            return .init(.border, .frame, .border, "边框底色", .picker, \FilmAdjustments.borderTone)
        case .flatField:
            return .init(.flatField, .frame, .flatField, "应用于本卷全部画格", .toggle, nil)
        case .rating:
            return .init(.rating, .info, .marks, "评分", .picker, nil)
        case .label:
            return .init(.label, .info, .marks, "色标", .picker, nil)
        case .favorite:
            return .init(.favorite, .info, .marks, "收藏", .toggle, nil)
        case .monochrome:
            return .init(.monochrome, .color, .monochrome, "黑白", .toggle, \FilmAdjustments.monochrome)
        case .filter:
            return .init(.filter, .color, .monochrome, "镜头滤镜", .picker, \FilmAdjustments.monochrome)
        case .filterStrength:
            return .init(.filterStrength, .color, .monochrome, "滤镜强度", .slider, \FilmAdjustments.monochrome,
                range: 0...1, defaultValue: MonochromeSettings().filterStrength, format: .scaled)
        case .toning:
            return .init(.toning, .color, .monochrome, "暗房调色", .picker, \FilmAdjustments.monochrome)
        case .toningStrength:
            return .init(.toningStrength, .color, .monochrome, "调色强度", .slider, \FilmAdjustments.monochrome,
                range: 0...1, defaultValue: MonochromeSettings().toningStrength, format: .scaled)
        case .paperWarmth:
            return .init(.paperWarmth, .color, .monochrome, "纸基色温", .slider, \FilmAdjustments.monochrome,
                range: -1...1, defaultValue: 0, format: .signedScaled)
        case .paperGrade, .highlightGrade, .shadowGrade:
            let titles: [AdjustmentControlSpec.ID: String] = [.paperGrade: "相纸号数", .highlightGrade: "亮部号数", .shadowGrade: "暗部号数"]
            return .init(id, .color, .monochrome, titles[id] ?? "", .slider, \FilmAdjustments.monochrome,
                range: 0...Double(PaperGrade.all.count - 1), step: 1,
                defaultValue: Double(PaperGrade.index(of: PaperGrade.normal)), format: .paperGrade)
        case .splitGrade:
            return .init(.splitGrade, .color, .monochrome, "亮部与暗部分开", .toggle, \FilmAdjustments.monochrome)
        case .toneCurve:
            return .init(.toneCurve, .develop, .curve, "色调曲线", .curve, \FilmAdjustments.toneCurve)
        }
    }
}
