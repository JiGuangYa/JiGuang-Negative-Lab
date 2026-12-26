import Testing
@testable import JNLCore

struct InterfaceLanguageTests {
    @Test func identifiersChooseTheExpectedLanguageAndRegion() {
        #expect(InterfaceLanguage(identifier: "en-GB") == .english)
        #expect(InterfaceLanguage(identifier: "ja_JP") == .japanese)
        #expect(InterfaceLanguage(identifier: "zh-TW") == .traditionalChinese)
        #expect(InterfaceLanguage(identifier: "zh-Hant-HK") == .traditionalChinese)
        #expect(InterfaceLanguage(identifier: "zh-CN") == .simplifiedChinese)
        #expect(InterfaceLanguage(identifier: "zh-Hans") == .simplifiedChinese)
        #expect(InterfaceLanguage(identifier: "fr-FR") == nil)
    }

    @Test func nativeNamesStayStableForThePicker() {
        #expect(InterfaceLanguage.system.nativeName == nil)
        #expect(InterfaceLanguage.simplifiedChinese.nativeName == "简体中文")
        #expect(InterfaceLanguage.traditionalChinese.nativeName == "繁體中文")
        #expect(InterfaceLanguage.english.nativeName == "English")
        #expect(InterfaceLanguage.japanese.nativeName == "日本語")
    }
}
