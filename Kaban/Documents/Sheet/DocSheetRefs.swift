import Foundation

/// Прямоугольник ячеек, обе границы внутри.
struct DocRange: Equatable, Hashable, Sendable {
    var top: Int, left: Int, bottom: Int, right: Int
    init(_ top: Int, _ left: Int, _ bottom: Int, _ right: Int) { self.top = top; self.left = left; self.bottom = bottom; self.right = right }
    init(_ a: CellRef, _ b: CellRef) { self.init(min(a.row, b.row), min(a.column, b.column), max(a.row, b.row), max(a.column, b.column)) }
    init(_ a: CellRef) { self.init(a, a) }
    var rows: Int { bottom - top + 1 }
    var columns: Int { right - left + 1 }
    var area: Int { rows * columns }
    var first: CellRef { CellRef(top, left) }
    func contains(_ r: CellRef) -> Bool { r.row >= top && r.row <= bottom && r.column >= left && r.column <= right }
    func clipped(rows: Int, columns: Int) -> DocRange? {
        guard top < rows, left < columns else { return nil }
        return DocRange(top, left, min(bottom, rows - 1), min(right, columns - 1))
    }
}

/// Пределы листа, как в Excel. Ссылки внутри формул правит `DocFormula`.
enum DocRefs {
    static let maxRows = 1_048_576, maxColumns = 16_384
}
