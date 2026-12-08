// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Unlimited undo and redo for one editing session: snapshots of the whole document.
/// A drag records once at its start (`record`), so it undoes in one step.
public struct EditHistory: Sendable {
    private var undoStack: [EditDocument] = []
    private var redoStack: [EditDocument] = []

    public init() {}

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }
    public var undoCount: Int { undoStack.count }

    /// Call before changing `current`.
    public mutating func record(_ current: EditDocument) {
        if undoStack.last == current { return }
        undoStack.append(current)
        redoStack.removeAll()
    }

    /// Drops the last record when the change it was taken for turned out to change nothing.
    public mutating func discardIfUnchanged(_ current: EditDocument) {
        if undoStack.last == current { undoStack.removeLast() }
    }

    public mutating func undo(_ current: EditDocument) -> EditDocument? {
        guard let previous = undoStack.popLast() else { return nil }
        redoStack.append(current)
        return previous
    }

    public mutating func redo(_ current: EditDocument) -> EditDocument? {
        guard let next = redoStack.popLast() else { return nil }
        undoStack.append(current)
        return next
    }
}
