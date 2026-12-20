import Observation

/// The macOS key window provides this interface. Other hosts can use the
/// same snapshot registrations with the in-process history below.
@MainActor
package protocol StudioUndoManaging: AnyObject {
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
package final class StudioUndoHistory: StudioUndoManaging {
    private struct Entry {
        var name = ""
        var apply: () -> Void
    }

    private var past: [Entry] = []
    private var future: [Entry] = []
    package private(set) var isUndoing = false
    private var isRedoing = false
    package var canUndo: Bool { !past.isEmpty }
    package var canRedo: Bool { !future.isEmpty }
    package var undoActionName: String? { past.last?.name }
    package var redoActionName: String? { future.last?.name }

    package func record(_ store: LibraryStore, action: @escaping @MainActor (LibraryStore) -> Void) {
        let entry = Entry { [weak store] in if let store { action(store) } }
        if isUndoing {
            future.append(entry)
        } else {
            if !isRedoing { future.removeAll() }
            past.append(entry)
        }
    }

    package func setActionName(_ name: String) {
        if isUndoing, !future.isEmpty {
            future[future.count - 1].name = name
        } else if !past.isEmpty {
            past[past.count - 1].name = name
        }
    }

    package func undo() {
        guard !isUndoing, !isRedoing, let entry = past.popLast() else { return }
        isUndoing = true
        defer { isUndoing = false }
        entry.apply()
    }

    package func redo() {
        guard !isUndoing, !isRedoing, let entry = future.popLast() else { return }
        isRedoing = true
        defer { isRedoing = false }
        entry.apply()
    }

    package func removeAllActions() {
        past.removeAll()
        future.removeAll()
    }

    package init() {}
}
