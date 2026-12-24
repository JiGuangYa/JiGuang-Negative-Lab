import Observation

/// The macOS key window provides this interface. Other hosts can use the
/// same snapshot registrations with the in-process history below.
@MainActor
package protocol StudioUndoManaging: AnyObject {
    var continuesGroup: Bool { get }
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

    // A group is replayed in reverse. Collect its inverse as one group
    // while replaying, so redo restores the original registration order.
    private weak var owner: LibraryStore?
    package var continuesGroup: Bool { !pending.isEmpty }
    private var groupingDepth = 0
    private var pending: [Entry] = []

    package func beginUndoGrouping() { groupingDepth += 1 }

    package func endUndoGrouping() {
        precondition(groupingDepth > 0)
        groupingDepth -= 1
        guard groupingDepth == 0, let last = pending.last else { return }
        let entries = pending
        pending.removeAll()
        append(Entry(name: last.name) { for entry in entries.reversed() { entry.apply() } })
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
        owner = store
        let entry = Entry { [weak store] in if let store { action(store) } }
        append(entry)
    }

    private func append(_ entry: Entry) {
        if groupingDepth > 0 {
            pending.append(entry)
        } else if isUndoing {
            future.append(entry)
        } else {
            if !isRedoing { future.removeAll() }
            past.append(entry)
        }
    }

    package func setActionName(_ name: String) {
        if groupingDepth > 0, !pending.isEmpty {
            pending[pending.count - 1].name = name
        } else if isUndoing, !future.isEmpty {
            future[future.count - 1].name = name
        } else if !past.isEmpty {
            past[past.count - 1].name = name
        }
    }

    package func undo() {
        guard groupingDepth == 0, !isUndoing, !isRedoing, let entry = past.popLast() else { return }
        isUndoing = true
        defer { isUndoing = false }
        beginUndoGrouping()
        entry.apply()
        endUndoGrouping()
    }

    package func redo() {
        guard groupingDepth == 0, !isUndoing, !isRedoing, let entry = future.popLast() else { return }
        isRedoing = true
        defer { isRedoing = false }
        beginUndoGrouping()
        entry.apply()
        endUndoGrouping()
    }

    package func removeAllActions() {
        pending.removeAll()
        owner?.clearEditHistory()
        past.removeAll()
        future.removeAll()
    }

    package init() {}
}
