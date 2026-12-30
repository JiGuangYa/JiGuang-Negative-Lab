import Observation

/// The macOS key window provides this interface. Other hosts can use the
/// same snapshot registrations with the in-process history below.
@MainActor
package protocol StudioUndoManaging: AnyObject {
    var continuesGroup: Bool { get }
    var isUndoing: Bool { get }
    var canUndo: Bool { get }
    var canRedo: Bool { get }
    var undoTitle: String? { get }
    var redoTitle: String? { get }
    func undo()
    func redo()
    func removeAllActions()
    func record(_ store: LibraryStore, named name: EditAction, action: @escaping @MainActor (LibraryStore) -> Void)
}

@MainActor @Observable
package final class StudioUndoHistory: StudioUndoManaging {
    private struct Entry {
        let name: EditAction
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
        append(Entry(name: isUndoing ? entries[0].name : last.name) { for entry in entries.reversed() { entry.apply() } })
    }

    private var past: [Entry] = []
    private var future: [Entry] = []
    package private(set) var isUndoing = false
    private var isRedoing = false
    package var canUndo: Bool { !past.isEmpty }
    package var canRedo: Bool { !future.isEmpty }
    package var undoTarget: StudioMessage? { past.last?.name.message }
    package var redoTarget: StudioMessage? { future.last?.name.message }
    package var undoTitle: String? { undoTarget?.text }
    package var redoTitle: String? { redoTarget?.text }
    package var undoActionName: String? { undoTitle }
    package var redoActionName: String? { redoTitle }

    package func record(_ store: LibraryStore, named name: EditAction, action: @escaping @MainActor (LibraryStore) -> Void) {
        owner = store
        let entry = Entry(name: name) { [weak store] in if let store { action(store) } }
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
