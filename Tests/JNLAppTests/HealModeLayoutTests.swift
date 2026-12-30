import AppKit
import JNLCore
import JNLStudio
import SwiftUI
import Testing
@testable import JNLApp

@MainActor
struct HealModeLayoutTests {
    /// Measure the shipping SwiftUI view without opening a window.
    @Test func localizedBrushAndSpotModesFitTheInspector() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        defer { TextScale.apply(.current()) }
        for language in ["zh-Hans", "zh-Hant", "en", "ja"] {
            let file = root.appendingPathComponent("Support/Localization/\(language).lproj/Localizable.strings")
            let data = try Data(contentsOf: file)
            let table = try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String])
            let title = try #require(table["inspector.brushMode"])
            let labels = try (#require(table["windows.heal"]), #require(table["windows.clone"]))
            for size in InterfaceTextSize.allCases {
                TextScale.apply(size)
                let brush = HealModePicker(title: title, selection: .constant(.clone), showsTitle: true, labels: labels)
                let spot = HealModePicker(title: try #require(table["inspector.spotMode"]), selection: .constant(.heal), labels: labels)
                let font = SwiftUI.Font.SwiftUI::system(size: 12 * TextScale.factor)
                let name = Text(verbatim: title).font(font).fixedSize()
                let nameSize = NSHostingView(rootView: name).fittingSize
                let intrinsic = NSHostingView(rootView: spot.fixedSize().scalesText()).fittingSize
                #expect(intrinsic.width > 0 && intrinsic.height > 0)
                let singleRow = max(nameSize.height, intrinsic.height)
                for width in [CGFloat(280), AppTheme.inspectorIdealWidth, 400] {
                    let available = width.withText - 28 // Inspector padding, 14 pt on either side.
                    let detail = "\(language) \(size) \(width) pt"
                    #expect(intrinsic.width <= available - 16, "Spot panel padding: \(detail)")
                    let view = brush.frame(width: available).fixedSize(horizontal: false, vertical: true).scalesText()
                    let fitted = NSHostingView(rootView: view).fittingSize
                    #expect(abs(fitted.width - available) < 1, "\(detail)")
                    if nameSize.width + 8 + intrinsic.width > available {
                        #expect(fitted.height >= nameSize.height + intrinsic.height, "Heading must stack: \(detail)")
                    } else {
                        #expect(abs(fitted.height - singleRow) < 1, "One row fits: \(detail)")
                    }
                }
            }
        }
    }
}
