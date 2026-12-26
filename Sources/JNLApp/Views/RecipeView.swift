import AppKit
import JNLStudio
import JNLCore
import SwiftUI

/// Hands a look to somebody else as a card, or tries one that was received.
struct RecipeView: View {
    @Environment(LibraryStore.self) private var store
    @State private var text = ""
    @State private var copied = false

    var body: some View {
        if let session = store.recipe {
            VStack(spacing: 0) {
                switch session.mode {
                case .share: share(session)
                case .open: open(session)
                }
                Divider()
                footer(session)
            }
            .frame(width: 900, height: 640)
            .background(.ultraThinMaterial)
        }
    }

    // MARK: Share

    // jnl-feature: recipe.share
    private func share(_ session: RecipeSession) -> some View {
        HStack(spacing: 0) {
            // jnl-feature: recipe.card
            RecipePictureView(picture: .card, revision: session.revision)
                .padding(20)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.black.opacity(0.18))
            Divider()
            Form {
                Section("配方") {
                    // jnl-feature: recipe.name
                    TextField("名称", text: Binding(get: { session.name }, set: { store.editRecipe(name: $0) }))
                    // jnl-feature: recipe.note
                    TextField("说明", text: Binding(get: { session.note }, set: { store.editRecipe(note: $0) }),
                              prompt: Text("可选，例如适合的光线"))
                    if !store.recipeFilmStock.isEmpty {
                        // jnl-feature: recipe.film
                        Toggle(isOn: Binding(get: { session.includesFilmStock },
                                             set: { store.editRecipe(includesFilmStock: $0) })) {
                            Text("注明胶片型号")
                            Text(store.recipeFilmStock)
                        }
                    }
                }
                values
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .frame(width: CGFloat(348).withText)
        }
    }

    // jnl-feature: recipe.values
    private var values: some View {
        Section {
            ForEach(Array(store.recipeLines.enumerated()), id: \.offset) { _, line in
                LabeledContent(line.title.text) {
                    Text(line.value.text).monospacedDigit()
                }
            }
            if store.recipeLines.isEmpty {
                Text("没有额外调整").foregroundStyle(.secondary)
            }
        } header: {
            Text("参数")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if store.recipe?.mode == .share {
                    Text("构图、裁剪、局部蒙版、除尘和色罩分析只属于这张照片，不会分享。")
                    if store.sharedRecipe?.colorLookFilename.isEmpty == false {
                        Text("LUT 只分享文件名，对方需要有同名的 LUT。")
                    }
                }
            }
            .foregroundStyle(.secondary)
        }
    }

    // MARK: Open

    // jnl-feature: recipe.open
    private func open(_ session: RecipeSession) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                // jnl-feature: recipe.link
                TextField("配方链接", text: $text, prompt: Text("粘贴 jnl-recipe: 开头的链接或整段文字"))
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
                    .onChange(of: text) { store.openRecipe(text: text) }
                PasteButton(payloadType: String.self) { items in
                    if let item = items.first { text = item }
                }
                .labelStyle(.iconOnly)
                // jnl-feature: recipe.file
                Button("选择配方卡…", systemImage: "qrcode.viewfinder") {
                    text = ""
                    store.chooseRecipeFile()
                }
            }
            .textControlSize(.large)
            .disabled(session.isBusy)
            .padding(16)
            Divider()
            if let recipe = session.opened {
                HStack(spacing: 0) {
                    // jnl-feature: recipe.preview
                    HStack(spacing: 14) {
                        if session.assetID != nil {
                            side("当前", .before, session)
                            side("配方", .after, session)
                        } else {
                            ContentUnavailableView("没有选中的照片", systemImage: "photo",
                                                   description: Text("可以先存储为预设，以后再使用。"))
                        }
                    }
                    .padding(18)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.black.opacity(0.18))
                    Divider()
                    Form {
                        Section {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(recipe.name.isEmpty ? L10n.text("未命名配方") : recipe.name).font(.headline)
                                if !recipe.filmStock.isEmpty { Text(recipe.filmStock).foregroundStyle(.secondary) }
                                if !recipe.note.isEmpty { Text(recipe.note).font(.callout) }
                            }
                            .textSelection(.enabled)
                            if store.recipeIsForAnotherFilm {
                                Label("为 \(recipe.filmStock) 调制，当前胶卷是 \(store.recipeFilmStock)，可能需要微调。",
                                      systemImage: "film")
                                    .foregroundStyle(.orange)
                            }
                            if store.recipeLacksColorLook {
                                Label("图库中没有 LUT“\(recipe.colorLookFilename)”，将按无 LUT 套用。",
                                      systemImage: "exclamationmark.triangle")
                                    .foregroundStyle(.orange)
                            }
                        }
                        values
                    }
                    .formStyle(.grouped)
                    .scrollContentBackground(.hidden)
                    .frame(width: CGFloat(300).withText)
                }
            } else {
                ContentUnavailableView {
                    Label(session.failure == nil ? "导入配方" : "无法读取配方",
                          systemImage: session.failure == nil ? "qrcode" : "exclamationmark.triangle")
                } description: {
                    Text(session.failure?.text ?? L10n.text("粘贴别人分享的配方链接，或选择保存下来的配方卡图片或截图。先预览效果，再决定是否应用。"))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay { if session.isBusy { ProgressView() } }
            }
        }
    }

    private func side(_ title: String, _ picture: RecipePicture, _ session: RecipeSession) -> some View {
        VStack(spacing: 8) {
            RecipePictureView(picture: picture, revision: session.revision)
            Text(L10n.text(title)).font(.callout.weight(.medium)).foregroundStyle(.secondary)
        }
    }

    // MARK: Footer

    private func footer(_ session: RecipeSession) -> some View {
        HStack(spacing: 12) {
            Button(session.file == nil && session.preset == nil ? "取消" : "完成") { store.endRecipe() }
                .keyboardShortcut(.cancelAction)
            Spacer()
            if session.mode == .share {
                if let file = session.file {
                    Label(file.lastPathComponent, systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green, .primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    // jnl-feature: recipe.reveal
                    Button("在访达中显示") { store.revealRecipeCard() }
                }
                // jnl-feature: recipe.copy
                Button(copied ? "已拷贝" : "拷贝链接", systemImage: copied ? "checkmark" : "link") { copyLink() }
                    .contentTransition(.symbolEffect(.replace))
                    .task(id: copied) {
                        guard copied else { return }
                        try? await Task.sleep(for: .seconds(2))
                        copied = false
                    }
                // jnl-feature: recipe.save
                Button("存储配方卡…", systemImage: "square.and.arrow.down") { store.saveRecipeCardWithPanel() }
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(session.isBusy)
            } else {
                if let preset = session.preset {
                    Label("已存储为“\(preset)”", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green, .primary)
                        .lineLimit(1)
                }
                // jnl-feature: recipe.preset
                Button("存储为预设", systemImage: "plus") { store.saveOpenedRecipeAsPreset() }
                    .disabled(session.opened == nil || session.preset != nil)
                // jnl-feature: recipe.apply
                Button {
                    store.applyRecipe()
                } label: {
                    Label(store.selectedAssetCount > 1 ? "应用到所选 \(store.selectedAssetCount) 张" : "应用到当前照片",
                          systemImage: "wand.and.stars")
                }
                .buttonStyle(.glassProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!store.canApplyRecipe)
            }
        }
        .padding(16)
    }

    private func copyLink() {
        guard let link = store.recipeLink else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(link, forType: .string)
        store.reportCopiedRecipe()
        copied = true
    }
}

/// One picture of the panel, redrawn a moment after the last change.
private struct RecipePictureView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.displayScale) private var displayScale
    let picture: RecipePicture
    let revision: Int
    @State private var image: StudioImage?
    @State private var failed = false

    private struct Input: Equatable {
        let revision: Int
        let edge: Int
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                if let image {
                    Image(nsImage: image.nsImage)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
                } else if failed {
                    Image(systemName: "photo.badge.exclamationmark").foregroundStyle(.secondary)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .task(id: Input(revision: revision, edge: Int(max(proxy.size.width, proxy.size.height) * displayScale))) {
                if image != nil { try? await Task.sleep(for: .milliseconds(120)) }
                guard !Task.isCancelled else { return }
                do {
                    let result = try await store.recipeImage(
                        picture, maxDimension: Int(max(proxy.size.width, proxy.size.height) * displayScale))
                    if !Task.isCancelled { (image, failed) = (result, false) }
                } catch {
                    if !Task.isCancelled { failed = !(error is CancellationError) }
                }
            }
        }
        .accessibilityElement()
        .accessibilityLabel(picture == .card ? "配方卡预览" : picture == .before ? "当前显影" : "应用配方后的效果")
    }
}
