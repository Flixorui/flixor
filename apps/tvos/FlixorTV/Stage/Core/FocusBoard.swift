//
//  FocusBoard.swift
//  FlixorTV
//
//  Focus for a screen made of rows: which row has focus and which item in each
//  row was last focused. Rows remember their item, grid lines carry the column
//  from one line to the next, and edges answer with a nudge.
//

import SwiftUI

struct BoardRow: Equatable, Identifiable {
    let id: String
    var count: Int
    /// Grid lines keep the same column when moving up and down between them.
    var isGrid = false
}

@MainActor
final class FocusBoard: ObservableObject {
    @Published private(set) var rows: [BoardRow] = []
    @Published private(set) var rowIndex = 0
    @Published private(set) var columns: [String: Int] = [:]
    @Published private(set) var nudge: EdgeNudge?
    private var nudgeToken = 0

    var currentRow: BoardRow? { rows.indices.contains(rowIndex) ? rows[rowIndex] : nil }
    var currentColumn: Int { currentRow.map { column($0.id) } ?? 0 }

    func column(_ rowID: String) -> Int {
        let count = rows.first { $0.id == rowID }?.count ?? 0
        return min(columns[rowID] ?? 0, max(0, count - 1))
    }

    func isFocused(_ rowID: String, _ index: Int) -> Bool {
        currentRow?.id == rowID && column(rowID) == index
    }

    /// Replaces the rows, keeping focus on the same row when it still exists.
    func setRows(_ new: [BoardRow]) {
        let rowsWithItems = new.filter { $0.count > 0 }
        guard rowsWithItems != rows else { return }
        let focusedID = currentRow?.id
        rows = rowsWithItems
        if let focusedID, let index = rows.firstIndex(where: { $0.id == focusedID }) {
            rowIndex = index
        } else {
            rowIndex = min(rowIndex, max(0, rows.count - 1))
        }
    }

    func focus(row rowID: String, column: Int? = nil) {
        guard let index = rows.firstIndex(where: { $0.id == rowID }) else { return }
        rowIndex = index
        if let column { columns[rowID] = max(0, min(column, rows[index].count - 1)) }
    }

    /// Sets the item a row remembers without moving focus there (Details' tab bar
    /// keeps its selected tab while the list of tabs changes).
    func setColumn(_ column: Int, for rowID: String) {
        guard columns[rowID] != column else { return }
        columns[rowID] = max(0, column)
    }

    func move(_ direction: RemoteDirection) -> MoveOutcome {
        guard let row = currentRow else { return direction == .up ? .exitUp : .edge }
        if direction.isHorizontal {
            let next = column(row.id) + direction.step
            guard next >= 0, next < row.count else { return edge(direction) }
            withAnimation(StageMotion.rowSlide) { columns[row.id] = next }
            return .handled
        }
        let next = rowIndex + direction.step
        if next < 0 { return .exitUp }
        guard next < rows.count else { return edge(direction) }
        let target = rows[next]
        withAnimation(StageMotion.rowTravel) {
            if row.isGrid, target.isGrid {
                columns[target.id] = min(column(row.id), target.count - 1)
            }
            rowIndex = next
        }
        return .handled
    }

    @discardableResult
    func edge(_ direction: RemoteDirection) -> MoveOutcome {
        nudgeToken += 1
        nudge = EdgeNudge(direction: direction, token: nudgeToken)
        return .edge
    }
}
