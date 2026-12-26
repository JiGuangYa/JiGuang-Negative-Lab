import Foundation
import JNLCore
import JNLStudio
import JNLStudioBridge

// Read exactly the catalogues the native inspector and menu resolve. Never
// bootstrap a real library just to emit presentation data.
private struct NoSources: ScanDecoder {
    func decode(_ url: URL, orientation: RAWSourceOrientation?, maxDimension: Int?) throws -> DecodedScan {
        throw CocoaError(.fileReadNoSuchFile)
    }
}

@MainActor
private func generate() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let platform = WebPlatform(environment: [:], root: root, defaults: UserDefaults(suiteName: root.lastPathComponent)!,
        choose: { _ in [] }, reveal: { _ in }, open: { _ in }, badge: { _ in }, attention: {})
    let store = LibraryStore(platform: platform) { PortableEngine(decoder: NoSources(), encoder: PortableTIFF()) }
    let controls: [[String: Any]] = store.adjustmentControls.map { control in
        var spec: [String: Any] = ["id": control.id.rawValue, "tab": control.tab.rawValue,
            "kind": control.kind.rawValue, "section": control.section.rawValue, "title": control.titleKey,
            "format": control.format.rawValue]
        spec["defaultValue"] = control.defaultValue
        spec["step"] = control.step
        spec["range"] = control.range.map { [$0.lowerBound, $0.upperBound] }
        return spec
    }
    let shortcuts: [[String: Any]] = (ShortcutSpec.menu + ShortcutSpec.workspace + ShortcutSpec.speedEdit).map {
        var value: [String: Any] = [
            "id": $0.speedEdit.map { "speedEdit.\($0.rawValue)" } ?? $0.command.id,
            "slot": $0.slot ?? "", "key": $0.key, "modifiers": $0.modifiers.rawValue,
            "scope": String(describing: $0.scope)
        ]
        if let speedEdit = $0.speedEdit { value["speedEdit"] = speedEdit.rawValue }
        return value
    }
    func row(_ item: StudioMenu.Item) -> [String: Any] {
        switch item {
        case .command(let command): ["command": command.id]
        case .roll(let command): ["roll": command.id]
        case .choices(let choices): ["choices": choices.rawValue]
        case .submenu(let family, let sections): ["menu": family.rawValue, "sections": sections.map { $0.map(row) }]
        }
    }
    let menus = StudioMenu.all.map { ["id": $0.id.rawValue, "sections": $0.sections.map { $0.map(row) }] as [String: Any] }
    let options = StudioOptions.self
    func limits(_ bounds: ClosedRange<Double>, step: Double = StudioOptions.stripEdgeStep) -> [Double] {
        [bounds.lowerBound, bounds.upperBound, step]
    }
    var values: [String: Any] = [
        "presetKeys": Dictionary(uniqueKeysWithValues: options.presetKeys.map { ($0.key.uuidString, $0.value) }),
        "stripFormats": Dictionary(uniqueKeysWithValues: options.stripFormats.map { ($0.key.uuidString, $0.value) }),
        "spotLimit": HealSpot.maximumCount, "strokeLimit": HealSpot.maximumPathPoints,
        "maskLimit": RadialLocalAdjustment.maximumCount, "brushDefault": HealSpot.defaultRadius,
        "reversedControls": store.adjustmentControls.filter(\.isReversed).map(\.id.rawValue),
        "controls": controls, "commands": store.commands.map { ["id": $0.id, "title": $0.titleKey] },
        "shortcutSpecs": shortcuts, "menuSpecs": menus, "bridgeVersion": bridgeVersion,
        "sizes": options.longEdges, "labels": options.colorLabels.map { String(describing: $0) },
        "cropOptions": options.cropRatios.map { ["id": $0.rawValue, "size": $0.dimensions ?? "", "extended": $0.usesFormatField] as [String: Any] },
        "ratios": Dictionary(uniqueKeysWithValues: options.cropRatios.map { ($0.rawValue, $0.longToShort ?? 0) }),
        "quality": Dictionary(uniqueKeysWithValues: PreviewQuality.allCases.map { ($0.rawValue, Int($0.maxDimension)) }),
        "stocks": options.filmStocks.map(\.name), "namedStocks": options.filmStocks.filter(\.isNameOnly).map(\.name), "formats": options.formats.map(\.rawValue),
        "depths": options.bitDepths.map(\.rawValue), "spaces": options.colorSpaces.map(\.rawValue),
        "printUnits": options.printUnits.map(\.rawValue), "printResolutions": options.printResolutions,
        "printPapers": Dictionary(uniqueKeysWithValues: options.printUnits.map { ($0.rawValue, ExportPrintSize.papers($0)) }),
        "printSides": Dictionary(uniqueKeysWithValues: options.printUnits.map {
            ($0.rawValue, [ExportPrintSize.sideRange.lowerBound * $0.perInch, ExportPrintSize.sideRange.upperBound * $0.perInch])
        }),
        "printSize": try JSONSerialization.jsonObject(with: JSONEncoder().encode(ExportPrintSize())),
        "sharpeningTargets": options.sharpeningTargets.map(\.rawValue),
        "sharpeningStrengths": options.sharpeningStrengths.map(\.rawValue),
        "sameNamePolicies": options.sameNamePolicies.map(\.rawValue),
        "shapes": options.frameShapes.map(\.rawValue), "mattes": options.frameMattes.map(\.rawValue),
        "captions": options.frameCaptions.map(\.rawValue),
        "printFits": options.printFits.map(\.rawValue),
        "printMargin": [PhotoPrintSettings.marginRange.lowerBound, PhotoPrintSettings.marginRange.upperBound, 1],
        "photoPrint": try JSONSerialization.jsonObject(with: JSONEncoder().encode(PhotoPrintSettings())),
        "contactLayouts": options.contactSheetLayouts.map(\.rawValue), "contactSizes": options.contactSheetSizes.map(\.rawValue),
        "contactPapers": options.contactSheetPapers.map(\.rawValue), "contactFormats": options.contactSheetFormats.map(\.rawValue),
        "contactTexts": options.contactSheetAnnotations.map(\.rawValue), "contactResolutions": options.contactSheetResolutions,
        "contactGrid": Dictionary(uniqueKeysWithValues: options.contactSheetLayouts.map { ($0.rawValue, [$0.columns, $0.rows]) }),
        "contactPage": Dictionary(uniqueKeysWithValues: options.contactSheetSizes.map { ($0.rawValue, [$0.width, $0.height]) }),
        "webStyles": options.webAlbumStyles.map(\.rawValue), "webPackagings": options.webAlbumPackagings.map(\.rawValue),
        "webCaptions": options.webAlbumCaptions.map(\.rawValue), "webLongEdges": options.webAlbumLongEdges,
        "webAlbum": try JSONSerialization.jsonObject(with: JSONEncoder().encode(WebAlbumRecipe())),
        "contactSheet": try JSONSerialization.jsonObject(with: JSONEncoder().encode(ContactSheetRecipe())),
        "sheet": try JSONSerialization.jsonObject(with: JSONEncoder().encode(ExportFrame())),
        "curveChannels": options.curveChannels.map(\.rawValue),
        "curveStyles": options.curveStyles.map { style in
            ["id": style.rawValue, "points": style.points.map { ["x": $0.x, "y": $0.y] }] as [String: Any]
        },
        "curveLimits": ["points": Double(ToneCurve.maximumPoints), "gap": ToneCurve.minimumGap, "drop": CurveDrag.dropDistance],
        "maskKinds": MaskKind.allCases.map(\.rawValue), "maskPartLimit": MaskComponent.limit,
        "photoScopes": PhotoScope.allCases.map(\.rawValue),
        "cropGuides": CropGuide.allCases.map(\.rawValue), "filters": options.monochromeFilters.map(\.rawValue), "tonings": options.monochromeTonings.map(\.rawValue),
        "paperGrades": PaperGrade.all.map { ["grade": $0, "label": PaperGrade.label($0), "slope": PaperGrade.slope($0)] as [String: Any] },
        "tokens": options.namingTokens.map(\.key), "groups": pasteOptions.map { $0.0 },
        "archiveLimits": ["equipment": FilmRollArchive.equipmentLimit, "notes": FilmRollArchive.notesLimit,
                          "minISO": FilmRollArchive.isoRange.lowerBound, "maxISO": FilmRollArchive.isoRange.upperBound],
        "speedEditSteps": Dictionary(uniqueKeysWithValues: SpeedEditControl.allCases.map { ($0.rawValue, $0.step) }),
        "speedEditPoints": SpeedEditControl.pointsPerStep,
        "fineTuneSteps": Dictionary(uniqueKeysWithValues: FineTuneControl.allCases.map { ($0.rawValue, $0.step) }),
        "standard": pasteOptions.compactMap { AdjustmentSyncGroups.standard.contains($0.1) ? $0.0 : nil },
        "clipping": ["highlightThreshold": Int(ClippingAnalysis.highlightThreshold), "shadowThreshold": Int(ClippingAnalysis.shadowThreshold),
                     "highlightColor": ClippingAnalysis.highlightColor.map(Int.init), "shadowColor": ClippingAnalysis.shadowColor.map(Int.init),
                     "channelOpacity": Int(ClippingAnalysis.channelOpacity), "fullOpacity": Int(ClippingAnalysis.fullOpacity)],
        "printMapFormats": PrintMapFormat.allCases.map(\.rawValue),
        "printMapSeconds": [PrintMapSettings.secondsRange.lowerBound, PrintMapSettings.secondsRange.upperBound],
        "castView": ["gain": [CastView.gain], "fade": CastView.fade, "grayLimit": [CastView.grayLimit],
                     "tones": CastView.tones, "shares": CastView.shares],
        "densitometer": ["zones": ToneZone.names, "limits": ToneZone.limits, "tint": ToneZone.tint.map(Int.init),
                         "opacity": Int(ToneZone.tintOpacity), "spots": LibraryStore.maximumDensitometerSpots] as [String: Any],
        "lightboxBackdrops": LightboxBackdrop.allCases.map(\.rawValue),
        "lightboxIntervals": LightboxSettings.intervals.map { Int($0) }, "loupeScales": LightboxSettings.loupeScales,
        "lightboxSettings": try JSONSerialization.jsonObject(with: JSONEncoder().encode(LightboxSettings())),
        "recordFields": FrameRecordField.allCases.map(\.rawValue),
        "processingFields": ProcessingField.allCases.map(\.rawValue),
        "colourProcesses": ProcessingRecord.colourProcesses,
        "searchFields": LibrarySearch.fields.mapValues(\.rawValue),
        "albumFields": SmartAlbumField.allCases.map { field in
            ["id": field.rawValue, "comparisons": field.comparisons.map(\.rawValue), "choices": field.choices, "isText": field.isText]
                as [String: Any]
        },
        "albumLimits": ["name": SmartAlbum.nameLimit, "rules": SmartAlbum.ruleLimit, "value": SmartAlbumRule.valueLimit],
        "consistencyIssues": RollConsistencyIssue.allCases.map(\.rawValue),
        "snapshotLimits": ["count": DevelopmentSnapshot.maximumCount, "name": DevelopmentSnapshot.nameLimit],
        "stripCounts": Array(options.stripCounts),
        "stripBatchModes": FilmStripBatchMode.allCases.map(\.rawValue),
        "mixerHues": MixerHue.allCases.map(\.rawValue),
        "stripRanges": ["mixer": limits(MixerBand.limits, step: 0.01), "presetAmount": limits(FilmAdjustments.presetAmounts, step: 1), "inset": limits(options.stripInsets), "gap": limits(options.stripGaps),
                        "cross": limits(options.stripCrossInsets),
                        "margin": limits(options.frameMargin, step: options.frameMarginStep), "quality": limits(options.quality, step: options.qualityStep)]
    ]
    values["defaults"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(FilmAdjustments()))
    values["recipe"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(ExportRecipe.standardJPEG))
    FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: values, options: .sortedKeys))
}

try generate()
