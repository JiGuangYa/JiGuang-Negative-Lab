import Observation

/// The macOS key window provides this interface. Other hosts can use the
/// same snapshot registrations with the in-process history below.
@MainActor
protocol StudioUndoManaging: AnyObject {
    var isUndoing: Bool { get }
    var canUndo: Bool { get }
    var canRedo: Bool { get }
    func undo()
    func redo()
    func removeAllActions()
    func setActionName(_ name: String)
    func record(_ store: LibraryStore, action: @escaping @MainActor (LibraryStore) -> Void)
}

@MainActor @Observable
final class StudioUndoHistory: StudioUndoManaging {
    private struct Entry {
        var name = ""
        var apply: () -> Void
    }

    private var past: [Entry] = []
    private var future: [Entry] = []
    private(set) var isUndoing = false
    private var isRedoing = false
    var canUndo: Bool { !past.isEmpty }
    var canRedo: Bool { !future.isEmpty }
    var undoActionName: String? { past.last?.name }
    var redoActionName: String? { future.last?.name }

    func record(_ store: LibraryStore, action: @escaping @MainActor (LibraryStore) -> Void) {
        let entry = Entry { [weak store] in if let store { action(store) } }
        if isUndoing {
            future.append(entry)
        } else {
            if !isRedoing { future.removeAll() }
            past.append(entry)
        }
    }

    func setActionName(_ name: String) {
        if isUndoing, !future.isEmpty {
            future[future.count - 1].name = name
        } else if !past.isEmpty {
            past[past.count - 1].name = name
        }
    }

    func undo() {
        guard !isUndoing, !isRedoing, let entry = past.popLast() else { return }
        isUndoing = true
        defer { isUndoing = false }
        entry.apply()
    }

    func redo() {
        guard !isUndoing, !isRedoing, let entry = future.popLast() else { return }
        isRedoing = true
        defer { isRedoing = false }
        entry.apply()
    }

    func removeAllActions() {
        past.removeAll()
        future.removeAll()
    }
}
