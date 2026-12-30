import Foundation
import JNLCore

package enum RecipeMode: String, Codable, Sendable {
    /// Hands the look of the selected photo to somebody else.
    case share
    /// Tries a look from somebody else on the selected photo.
    case open
}

/// The recipe being shared or opened. Never saved.
package struct RecipeSession: Equatable, Sendable {
    package let mode: RecipeMode
    /// The photo on the card, or the one the recipe is tried on.
    package let assetID: UUID?
    package internal(set) var name = ""
    package internal(set) var note = ""
    package internal(set) var includesFilmStock = true
    package internal(set) var opened: SharedRecipe?
    package internal(set) var failure: StudioMessage?
    /// A card is being read or written.
    package internal(set) var isBusy = false
    /// The saved card.
    package internal(set) var file: URL?
    /// The name the opened recipe was saved under.
    package internal(set) var preset: String?
    /// Changes whenever the pictures do.
    package internal(set) var revision = 0
}

package enum RecipePicture: String, Codable, Sendable {
    case card, before, after
}

/// One setting of a recipe, for the card and the panel.
package struct RecipeLine: Equatable, Sendable {
    package let title: StudioMessage
    package let value: StudioMessage
}

package extension LibraryStore {
    var canShareRecipe: Bool { canDevelopSelection && selectedAsset?.isDeveloped == true && !isPhotoWaiting }
    var canImportRecipe: Bool { selectedSection != .trash }

    func beginSharingRecipe() {
        guard canShareRecipe, let asset = selectedAsset else { return }
        finishSpatialEditing(silent: true)
        var session = RecipeSession(mode: .share, assetID: asset.id)
        session.name = suggestedRecipeName(for: asset)
        recipePicture = nil
        recipe = session
    }

    func beginOpeningRecipe() {
        guard canImportRecipe else { return }
        finishSpatialEditing(silent: true)
        recipe = RecipeSession(mode: .open, assetID: canDevelopSelection ? selectedAssetID : nil)
    }

    func endRecipe() {
        recipeTask?.cancel()
        recipeTask = nil
        recipePicture = nil
        recipe = nil
    }

    private func suggestedRecipeName(for asset: FilmAsset) -> String {
        if let preset = activeDevelopmentPreset { return L10n.text(preset.name) }
        if let snapshot = asset.snapshots?.last(where: { $0.matches(asset) }) { return snapshot.name }
        let stock = location(of: asset.id).map { rolls[$0.roll].filmStock } ?? ""
        return stock.isEmpty ? L10n.catalogueTitle("recipe.untitled", fallback: "我的配方")
            : L10n.catalogueTitle("recipe.named", fallback: "%@ 配方").replacingOccurrences(of: "%@", with: stock)
    }

    // MARK: Contents

    /// What the panel shows: the photo's own look, or the one that was opened.
    var sharedRecipe: SharedRecipe? {
        guard let session = recipe else { return nil }
        guard session.mode == .share else { return session.opened }
        guard let asset = session.assetID.flatMap({ asset(withID: $0) }) else { return nil }
        return SharedRecipe(
            name: session.name, note: session.note, filmStock: session.includesFilmStock ? recipeFilmStock : "",
            colorLookFilename: colorLook(for: asset)?.sourceFilename ?? "", adjustments: asset.adjustments
        )
    }

    /// The film of the photo's own roll.
    var recipeFilmStock: String {
        recipe?.assetID.flatMap { location(of: $0) }.map { rolls[$0.roll].filmStock } ?? ""
    }

    /// The same LUT in this library, found by its file name.
    var recipeColorLook: ColorLook? {
        guard let name = sharedRecipe?.colorLookFilename, !name.isEmpty else { return nil }
        return customColorLooks.first { $0.sourceFilename.compare(name, options: .caseInsensitive) == .orderedSame }
    }

    var recipeLacksColorLook: Bool {
        sharedRecipe?.colorLookFilename.isEmpty == false && recipeColorLook == nil
    }

    /// A recipe made for another film rarely fits as it is.
    var recipeIsForAnotherFilm: Bool {
        guard recipe?.mode == .open, let stock = sharedRecipe?.filmStock, !stock.isEmpty, !recipeFilmStock.isEmpty else { return false }
        return stock.compare(recipeFilmStock, options: [.caseInsensitive, .diacriticInsensitive]) != .orderedSame
    }

    /// Every setting that changes the picture, in the order of the inspector.
    var recipeLines: [RecipeLine] {
        guard let shared = sharedRecipe else { return [] }
        let values = shared.adjustments
        var lines = [RecipeLine]()
        func add(_ key: String, _ title: String, _ value: StudioMessage) {
            lines.append(RecipeLine(title: StudioMessage(key, title), value: value))
        }
        let sliders: [(AdjustmentControlSpec.ID, Double)] = [
            (.exposure, values.exposure), (.contrast, values.contrast), (.highlights, values.highlights),
            (.shadows, values.shadows), (.whites, values.whites), (.blacks, values.blacks),
            (.highlightRollOff, values.highlightRollOff ?? 0), (.shadowRollOff, values.shadowRollOff ?? 0),
            (.temperature, values.temperature), (.tint, values.tint)
        ]
        for (id, value) in sliders where value != 0 {
            let control = control(id)
            add(control.titleKey, control.title, .literal(control.format.display(control.shown(value))))
        }
        if values.saturation != 0 {
            let control = control(.localSaturation)
            add(control.titleKey, control.title, .literal(control.format.display(values.saturation)))
        }
        func strength(_ value: Double) -> String { AdjustmentControlSpec.Format.scaled.display(value) }
        for (range, title) in [(TonalRange.shadows, L10n.text("阴影着色")), (.midtones, L10n.text("中间调着色")), (.highlights, L10n.text("高光着色"))] {
            let wheel = values.resolvedColorGrading[range]
            if wheel.amount > 0 {
                add("recipe.grade." + range.rawValue, title,
                    .literal(AdjustmentControlSpec.Format.degrees.display(wheel.hueDegrees) + " · " + strength(wheel.amount)))
            }
        }
        let shown = values.activeMonochrome == nil ? CurveChannel.allCases : [.master]
        if let curve = values.toneCurve, case let bent = shown.filter({ !ToneCurve.isLine(curve[$0]) }), !bent.isEmpty {
            let names = bent.map { StudioMessage("curve." + $0.rawValue, $0.title) }
            add("inspector.toneCurve", "色调曲线", names.dropFirst().reduce(names[0]) { $0 + .literal(" · ") + $1 })
        }
        if let mono = values.activeMonochrome {
            let filter = StudioMessage("mono.filter." + mono.filter.rawValue, mono.filter == .none ? mono.filter.title : mono.filter.title + "滤镜")
            add("inspector.monochrome", "黑白", mono.filter == .none ? filter : filter + .literal(" · " + strength(mono.filterStrength)))
            if mono.isSplitGrade {
                for (id, grade) in [(AdjustmentControlSpec.ID.highlightGrade, mono.highlightPaperGrade), (.shadowGrade, mono.shadowPaperGrade)] {
                    add(control(id).titleKey, control(id).title, .literal(PaperGrade.label(grade)))
                }
            } else if mono.changesContrast {
                add("inspector.paperGrade", "相纸号数", .literal(PaperGrade.label(mono.shadowPaperGrade)))
            }
            if mono.toning != .none {
                add("inspector.toning", "暗房调色",
                    StudioMessage("mono.toning." + mono.toning.rawValue, mono.toning.title) + .literal(" · " + strength(mono.toningStrength)))
            }
            if mono.paperWarmth != 0 {
                add("inspector.paperWarmth", "纸基色温", .literal(control(.paperWarmth).format.display(mono.paperWarmth)))
            }
        }
        if !shared.colorLookFilename.isEmpty { add("inspector.lut", "3D LUT", .literal(shared.colorLookFilename)) }
        return lines
    }

    // MARK: Sharing

    func editRecipe(name: String? = nil, note: String? = nil, includesFilmStock: Bool? = nil) {
        guard var session = recipe, session.mode == .share else { return }
        if let name { session.name = String(name.prefix(200)) }
        if let note { session.note = String(note.prefix(400)) }
        if let includesFilmStock { session.includesFilmStock = includesFilmStock }
        guard session != recipe else { return }
        session.revision += 1
        session.file = nil
        recipe = session
    }

    /// The line to paste into a chat.
    var recipeLink: String? {
        guard recipe?.mode == .share else { return nil }
        return sharedRecipe?.link
    }

    func reportCopiedRecipe() {
        statusNotice = StudioMessage("studio.recipeCopied", "配方链接已拷贝，粘贴到聊天或帖子里即可分享")
    }

    /// The finished card in its full size.
    private func recipeCard() async throws -> (raster: PrintRaster, link: String) {
        guard let session = recipe, session.mode == .share, let shared = sharedRecipe,
              let asset = session.assetID.flatMap({ asset(withID: $0) }), let render = comparisonRender(nil, for: asset),
              let code = QRCode(shared.link) else { throw CancellationError() }
        let engine = exportPipeline
        let edge = CGFloat(max(RecipeCard.pictureWidth, RecipeCard.pictureHeight))
        if recipePicture?.fingerprint != render.fingerprint {
            let image = try await engine.thumbnail(
                for: asset, colorLook: colorLook(for: asset), flatFieldProfile: flatFieldProfile(for: asset),
                rollDensityReference: renderedRollDensityReference(for: asset), maxDimension: edge
            )
            recipePicture = ContactPicture(fingerprint: render.fingerprint, raster: try await Task.detached { try engine.raster(image) }.value)
        }
        let photo = recipePicture?.raster
        let text = RecipeCardText(
            name: shared.name, film: shared.filmStock, note: shared.note,
            rows: recipeLines.map { .init(title: $0.title.text, value: $0.value.text) },
            hint: L10n.catalogueTitle("recipe.hint", fallback: "在 JiGuang Negative Lab 中导入")
        )
        let raster = try await Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            return RecipeCard.draw(picture: photo, code: code, text: text, typesetter: engine.typesetter)
        }.value
        return (raster, shared.link)
    }

    func saveRecipeCardWithPanel() {
        guard let session = recipe, session.mode == .share, !session.isBusy else { return }
        let title = ExportFilenameTemplate.sanitizedComponent(sharedRecipe?.name ?? "")
        let name = L10n.catalogueTitle("recipe.filename", fallback: "%@ 配方卡")
            .replacingOccurrences(of: "%@", with: title.isEmpty ? "JNL" : title)
        guard let url = platform.choose(.recipeCard(name + ".jpg")).first else { return }
        saveRecipeCard(to: url)
    }

    @discardableResult
    func saveRecipeCard(to url: URL) -> Task<Void, Never>? {
        guard recipe?.mode == .share, recipe?.isBusy == false else { return nil }
        let url = Self.withExtension("jpg", url, accepting: ["jpg", "jpeg"])
        recipe?.isBusy = true
        let task = Task { [weak self] in
            guard let self else { return }
            do {
                let card = try await recipeCard()
                let engine = exportPipeline
                try Task.checkCancellation()
                try await Task.detached(priority: .userInitiated) {
                    let options: Data.WritingOptions = FileManager.default.fileExists(atPath: url.path) ? .atomic : .withoutOverwriting
                    try PrintFile.jpeg(engine.jpeg(card.raster, quality: 0.94), pixelsPerInch: 300, comment: Data(card.link.utf8))
                        .write(to: url, options: options)
                }.value
                recipe?.file = url
                statusNotice = StudioMessage("studio.recipeSaved", "配方卡已保存：%@", url.lastPathComponent)
            } catch {
                if !(error is CancellationError) {
                    alert = StudioMessage("studio.recipeSaveFailed", "配方卡没有保存：") + .failure(error)
                }
            }
            recipe?.isBusy = false
            recipeTask = nil
        }
        recipeTask = task
        return task
    }

    func revealRecipeCard() {
        if let file = recipe?.file { platform.reveal(file) }
    }

    // MARK: Opening

    func openRecipe(text: String) {
        guard recipe?.mode == .open, recipe?.isBusy == false else { return }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return show(nil, failure: nil)
        }
        do { show(try SharedRecipe(text: text), failure: nil) }
        catch { show(nil, failure: Self.recipeFailure(error)) }
    }

    func chooseRecipeFile() {
        guard recipe?.mode == .open, recipe?.isBusy == false, let url = platform.choose(.importRecipe).first else { return }
        openRecipe(file: url)
    }

    /// A card as it was saved still carries its recipe as text. Once a chat
    /// has recompressed it, or in a screenshot, only the QR code is left.
    @discardableResult
    func openRecipe(file url: URL) -> Task<Void, Never>? {
        guard recipe?.mode == .open, recipe?.isBusy == false else { return nil }
        recipe?.isBusy = true
        let engine = exportPipeline
        let task = Task { [weak self] in
            var found: SharedRecipe?, failure: StudioMessage?
            do {
                found = try await Self.recipe(in: url, engine)
            } catch {
                failure = Self.recipeFailure(error)
            }
            guard let self, !Task.isCancelled, recipe != nil else { return }
            recipe?.isBusy = false
            recipeTask = nil
            show(found, failure: failure)
        }
        recipeTask = task
        return task
    }

    private nonisolated static func recipe(in url: URL, _ engine: any StudioImageEngine) async throws -> SharedRecipe {
        let size = try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int ?? 0
        // Cards take a few megabytes. Never load a scan by accident.
        guard size <= 64 << 20 else { throw SharedRecipeError.notFound }
        do {
            return try SharedRecipe(file: Data(contentsOf: url))
        } catch SharedRecipeError.notFound {
            guard StudioGeometry.supportedExtensions.contains(url.pathExtension.lowercased()), !StudioGeometry.isRAW(url)
            else { throw SharedRecipeError.notFound }
        }
        let image = try await engine.thumbnail(
            for: FilmAsset(url: url, adjustments: .neutral), colorLook: nil, flatFieldProfile: nil,
            rollDensityReference: nil, maxDimension: 3200
        )
        return try await Task.detached(priority: .userInitiated) {
            var failure: any Error = SharedRecipeError.notFound
            for text in QRReader.texts(in: try engine.raster(image)) {
                do { return try SharedRecipe(text: text) } catch { failure = error }
            }
            throw failure
        }.value
    }

    private func show(_ found: SharedRecipe?, failure: StudioMessage?) {
        guard var session = recipe, session.opened != found || session.failure != failure else { return }
        session.opened = found
        session.failure = failure
        session.preset = nil
        session.revision += 1
        recipe = session
    }

    private nonisolated static func recipeFailure(_ error: any Error) -> StudioMessage {
        switch error as? SharedRecipeError {
        case .notFound: StudioMessage("studio.recipeNotFound", "没有找到配方。请粘贴以 jnl-recipe: 开头的链接，或选择配方卡图片。")
        case .newerVersion: StudioMessage("studio.recipeNewer", "这个配方来自更新版本的 JNL，请先升级软件。")
        case .damaged: StudioMessage("studio.recipeDamaged", "配方不完整或已损坏，请重新拷贝整条链接。")
        case nil: .failure(error)
        }
    }

    /// The opened recipe with a LUT of this library, as it would be applied.
    private var openedAdjustments: FilmAdjustments? {
        guard recipe?.mode == .open, var values = recipe?.opened?.adjustments else { return nil }
        values.colorLookID = recipeColorLook?.id
        return values
    }

    /// How the film edge is shown is up to the photo, not to the recipe.
    private static func apply(_ values: FilmAdjustments, to asset: inout FilmAsset) {
        let edge = asset.adjustments.resolvedFilmEdgeChoice, tone = asset.adjustments.borderTone
        asset.takeLook(asset.adjustments.applyingPreset(values))
        asset.adjustments.setFilmEdgeChoice(edge)
        asset.adjustments.borderTone = tone
        asset.markDeveloped()
    }

    var canApplyRecipe: Bool { openedAdjustments != nil && canDevelopSelection && !isSelectionHeld() }

    func applyRecipe() {
        guard canApplyRecipe, let values = openedAdjustments, let shared = recipe?.opened else { return }
        let selected = effectiveSelectionIDs, ids = changeable(selected, orSay: true)
        guard !ids.isEmpty else { return }
        let missing = recipeLacksColorLook
        isShowingOriginal = false
        isEditingFilmAperture = false
        guard registerUndo(.init(.recipe), changing: ids) else { return }
        for id in ids {
            mutateAsset(id) { asset in
                Self.apply(values, to: &asset)
                asset.isEdited = true
            }
        }
        syncActiveDevelopmentPreset()
        saveLibrary()
        endRecipe()
        let name = recipeTitle(shared)
        var message = selected.count > 1
            ? StudioMessage("studio.recipeAppliedBatch", "已对 %@ 张应用配方“%@”", ids.count, name)
            : StudioMessage("studio.recipeApplied", "已应用配方“%@”", name)
        if missing { message += StudioMessage("studio.recipeWithoutLUT", "，图库中没有 LUT“%@”，已按无 LUT 套用", shared.colorLookFilename) }
        answer(message + leftAlone(of: selected))
    }

    private func recipeTitle(_ shared: SharedRecipe) -> String {
        shared.name.isEmpty ? L10n.catalogueTitle("recipe.untitled", fallback: "我的配方") : shared.name
    }

    /// Never replaces a preset of the same name.
    func saveOpenedRecipeAsPreset() {
        guard canEditSideFile(.presets), let values = openedAdjustments, let shared = recipe?.opened, recipe?.preset == nil else { return }
        let name = uniqueCustomPresetName(base: recipeTitle(shared), in: allDevelopmentPresets)
        do {
            guard let preset = try saveDevelopmentPreset(named: name, adjustments: values,
                                                         summary: shared.note.isEmpty ? shared.filmStock : shared.note) else { return }
            recipe?.preset = preset.name
            syncActiveDevelopmentPreset()
            statusNotice = StudioMessage("studio.savedPreset", "已存储显影预设“%@”", preset.name)
        } catch {
            alert = .failure(error)
        }
    }

    // MARK: Pictures

    /// The card, or the photo without and with the opened recipe.
    func recipeImage(_ picture: RecipePicture, maxDimension: Int) async throws -> StudioImage {
        let limit = min(2400, max(120, maxDimension))
        if picture == .card {
            let card = try await recipeCard().raster
            let engine = pipeline
            return try await Task.detached(priority: .userInitiated) {
                let scale = Double(limit) / Double(max(card.width, card.height))
                return try engine.image(scale >= 1 ? card : card.scaled(to: Int(Double(card.width) * scale), Int(Double(card.height) * scale)))
            }.value
        }
        guard let session = recipe, session.mode == .open, var asset = session.assetID.flatMap({ asset(withID: $0) }),
              !isSourceMissing(asset) else { throw CancellationError() }
        if picture == .after {
            guard let values = openedAdjustments else { throw CancellationError() }
            Self.apply(values, to: &asset)
        }
        guard let render = comparisonRender(nil, for: asset) else { throw CancellationError() }
        return try await comparisonImage(render, maxDimension: CGFloat(limit))
    }
}
