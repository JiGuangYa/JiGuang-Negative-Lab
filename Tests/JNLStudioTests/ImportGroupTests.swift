import Foundation
import Testing
@testable import JNLStudio

@Suite(.serialized) @MainActor
struct ImportGroupTests {
    private func folder(_ path: String) -> URL { URL(fileURLWithPath: "/Photos/" + path, isDirectory: true) }
    private func names(_ paths: String...) -> [String] { ImportGroup.names(of: paths.map(folder)) }

    @Test func namesComeFromTheFolders() {
        #expect(names("京都", "奈良") == ["京都", "奈良"])
        // Only the ones that clash get their parent in front.
        #expect(names("2023/01", "2024/01", "2024/02") == ["2023 / 01", "2024 / 01", "02"])
        #expect(names("a/x/01", "b/x/01") == ["a / x / 01", "b / x / 01"])
        #expect(names("roll", "b/Roll") == ["Photos / roll", "b / Roll"])
        // A folder that only names the file type says nothing about the roll.
        #expect(names("Roll 01/RAW", "Roll 02/jpg") == ["Roll 01", "Roll 02"])
        #expect(names("Roll 01/RAW", "Roll 01/JPG", "Roll 02/RAW") == ["Roll 01 / RAW", "Roll 01 / JPG", "Roll 02"])
        #expect(names("a/01/RAW", "a/01/JPG", "b/01") == ["01 / RAW", "01 / JPG", "01"])
        #expect(names("Roll 01", "Roll 01/TIFF") == ["Roll 01", "Roll 01 / TIFF"])
        // Names stay different even where the folders above run out.
        let roots = ImportGroup.names(of: ["/", "/RAW", "/01", "/01 "].map { URL(fileURLWithPath: $0, isDirectory: true) })
        #expect(Set(roots).count == 4 && roots.allSatisfy { !$0.isEmpty })
    }

    @Test func foldersKeepTheirFilesAndSortNaturally() {
        let files = ["Roll 10/a.png", "Roll 2/a.png", "Roll 10/b.png", "x.png"].map { URL(fileURLWithPath: "/Photos/" + $0) }
        let groups = ImportGroup.groups(of: files)
        #expect(groups.map(\.name) == ["Photos", "Roll 2", "Roll 10"])
        #expect(groups.map { $0.files.map(\.lastPathComponent) } == [["x.png"], ["a.png"], ["a.png", "b.png"]])
    }

    /// Writes files with contents of their own and returns the folder.
    @discardableResult
    private func write(_ files: String..., in library: DarkroomLibrary) throws -> URL {
        let root = library.root.appendingPathComponent("Scans", isDirectory: true)
        for file in files {
            let url = root.appendingPathComponent(file)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("scan \(file)".utf8).write(to: url)
        }
        return root
    }

    @Test func everyFolderBecomesARollInOneStep() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        let root = try write("京都/1.png", "京都/2.png", "奈良/1.png", "notes/readme.txt", in: library)
        library.platform.answers = [""]
        await store.importURLs([root])
        #expect(library.platform.prompts == [.importFolders])
        #expect(store.rolls.dropFirst().map(\.name) == ["京都", "奈良"])
        #expect(store.rolls.dropFirst().map(\.assets.count) == [2, 1])
        #expect(store.rolls[2].sourceFolder?.lastPathComponent == "奈良")
        #expect(store.rolls[2].assets[0].url.deletingLastPathComponent().lastPathComponent == "奈良")
        #expect(store.selectedRollID == store.rolls[1].id && store.selectedAssetID == store.filteredAssets.first?.id)
        #expect(store.statusNotice.parts.map(\.key) == ["studio.import", "studio.intoRolls"])
        library.undo()
        #expect(store.rolls.count == 1 && !store.canPerform(.undo))
        store.perform(.redo)
        #expect(store.rolls.count == 3)
    }

    @Test func oneRollOrNothing() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        let root = try write("a/1.png", "b/2.png", in: library)
        library.platform.answers = [nil, StudioPrompt.alternativeAnswer]
        await store.importURLs([root])
        #expect(store.rolls.count == 1 && !store.canPerform(.undo))
        await store.importURLs([root])
        #expect(store.rolls.count == 2 && store.rolls[1].name == "Scans" && store.rolls[1].assets.count == 2)
    }

    @Test func oneFolderAndAnExistingRollNeverAsk() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        let root = try write("a/1.png", "b/2.png", in: library)
        await store.importURLs([root.appendingPathComponent("a", isDirectory: true)])
        #expect(store.rolls.last?.name == "a")
        await store.importURLs([root], into: store.rolls[0].id)
        // The photo of "a" is known, "b" goes into the roll.
        #expect(library.platform.prompts == [.duplicateImport] && store.rolls.count == 2 && store.rolls[0].assets.count == 2)
    }

    @Test func looseFilesAndDuplicatesFollowTheSameRule() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        let root = try write("a/1.png", "a/2.png", "b/1.png", "c/1.png", in: library)
        await store.importURLs([root.appendingPathComponent("a", isDirectory: true)])
        library.platform.prompts = []
        library.platform.answers = [nil, ""]
        // "a" holds nothing new, a file of "b" was picked by itself.
        await store.importURLs([root.appendingPathComponent("a", isDirectory: true), root.appendingPathComponent("b/1.png"),
                                root.appendingPathComponent("c", isDirectory: true)])
        #expect(library.platform.prompts == [.duplicateImport, .importFolders])
        #expect(store.rolls.map(\.name) == ["测试", "a", "b", "c"])
        library.undo()
        // Only one folder is left: no question, and its own name.
        library.platform.prompts = []
        await store.importURLs([root.appendingPathComponent("a", isDirectory: true), root.appendingPathComponent("b", isDirectory: true)])
        #expect(library.platform.prompts == [.duplicateImport] && store.rolls.map(\.name) == ["测试", "a", "b"])
    }
}
