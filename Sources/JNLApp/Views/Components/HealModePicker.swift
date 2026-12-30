import JNLCore
import JNLStudio
import SwiftUI

/// The brush setting shares its row with a heading when both fit.
/// Individual repairs already have a heading in the selected spot panel.
struct HealModePicker: View {
    let title: String
    @Binding var selection: HealSpotMode
    var showsTitle = false
    var labels = (heal: L10n.text("修复"), clone: L10n.text("仿制"))

    private var heading: some View {
        Text(title)
            .font(.system(size: 12))
            .foregroundStyle(AppTheme.secondaryLabel)
            .fixedSize()
            .accessibilityHidden(true)
    }

    private var picker: some View {
        Picker(title, selection: $selection) {
            Text(labels.heal).tag(HealSpotMode.heal)
            Text(labels.clone).tag(HealSpotMode.clone)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .textControlSize(.small)
    }

    var body: some View {
        if showsTitle {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 0) {
                    heading
                    Spacer(minLength: 8)
                    picker.fixedSize()
                }
                VStack(alignment: .leading, spacing: 6) {
                    heading
                    picker
                }
            }
        } else {
            picker
        }
    }
}
