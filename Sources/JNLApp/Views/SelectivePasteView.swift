import JNLStudio
import JNLCore
import SwiftUI

extension AdjustmentSyncGroups {
    var symbol: String {
        switch self {
        // jnl-feature: paste.conversion
        case .negativeConversion: "wand.and.stars"
        // jnl-feature: paste.tone
        case .tone: "sun.max"
        // jnl-feature: paste.white
        case .whiteBalance: "thermometer.medium"
        // jnl-feature: paste.mono
        // jnl-feature: paste.curve
        case .toneCurve: "point.topleft.down.to.point.bottomright.curvepath"
        case .chromaNoiseReduction: "circle.dotted"
        case .monochrome: "circle.lefthalf.filled"
        // jnl-feature: paste.grade
        case .colorGrading: "paintpalette"
        // jnl-feature: paste.lut
        case .colorLook: "cube.transparent"
        // jnl-feature: paste.skin
        case .skinProtection: "person.crop.circle"
        // jnl-feature: paste.border
        case .sprocketBorder: "film"
        // jnl-feature: paste.masks
        case .localAdjustments: "circle.dotted"
        // jnl-feature: paste.orientation
        case .orientation: "rotate.right"
        // jnl-feature: paste.crop
        case .crop: "crop"
        // jnl-feature: paste.heal
        case .healSpots: "bandage"
        default: "slider.horizontal.3"
        }
    }
}

/// Lets the user choose which parts of the copied development to paste.
struct SelectivePasteView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var groups: AdjustmentSyncGroups = .standard

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("选择性粘贴显影设置")
                    .font(.title3.weight(.semibold))
                if let clipboard = store.adjustmentClipboard {
                    Text("来源：\(clipboard.sourceFilename) → 目标：所选 \(store.selectedAssetCount) 张")
                        .font(.callout)
                        .foregroundStyle(AppTheme.secondaryLabel)
                }
            }

            VStack(spacing: 0) {
                ForEach(AdjustmentSyncGroups.orderedGroups, id: \.rawValue) { group in
                    if group != AdjustmentSyncGroups.orderedGroups.first { Divider().padding(.leading, 40) }
                    Toggle(isOn: binding(for: group)) {
                        HStack(spacing: 10) {
                            Image(systemName: group.symbol)
                                .frame(width: 20)
                                .foregroundStyle(AppTheme.accent)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(group.title)
                                Text(group.detail)
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.secondaryLabel)
                            }
                            Spacer(minLength: 0)
                        }
                    }
                    .toggleStyle(.checkbox)
                    .padding(.vertical, 7)
                    .padding(.horizontal, 10)
                }
            }
            .jnlPanel(cornerRadius: 12)

            HStack {
                // jnl-feature: paste.all
                Button("全选") { groups = .all }
                // jnl-feature: paste.standard
                Button("仅全局外观") { groups = .standard }
                Spacer()
                Button("取消", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("粘贴") {
                    store.pasteSelection(groups)
                    dismiss()
                }
                .buttonStyle(.glassProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!store.canPaste(groups))
            }
        }
        .padding(20)
        .frame(width: CGFloat(460).withText)
        .onAppear { groups = store.pasteGroups }
    }

    private func binding(for group: AdjustmentSyncGroups) -> Binding<Bool> {
        Binding(
            get: { groups.contains(group) },
            set: { isOn in
                if isOn { groups.insert(group) } else { groups.remove(group) }
            }
        )
    }
}
