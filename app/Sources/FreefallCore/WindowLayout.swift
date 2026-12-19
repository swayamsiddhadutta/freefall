import Foundation

/// Fractions of the usable screen in Quartz points (top-left origin).
public enum WindowLayout: String, CaseIterable, Sendable {
    case leftHalf = "left-half", rightHalf = "right-half", topHalf = "top-half", bottomHalf = "bottom-half"
    case leftThird = "left-third", centerThird = "center-third", rightThird = "right-third"
    case topThird = "top-third", middleThird = "middle-third", bottomThird = "bottom-third"
    case topLeft = "top-left", topRight = "top-right", bottomLeft = "bottom-left", bottomRight = "bottom-right"
    case maximize

    public func frame(in area: CGRect) -> CGRect {
        let column: Int, row: Int, columns: Int, rows: Int
        switch self {
        case .leftHalf: (column, row, columns, rows) = (0, 0, 2, 1)
        case .rightHalf: (column, row, columns, rows) = (1, 0, 2, 1)
        case .topHalf: (column, row, columns, rows) = (0, 0, 1, 2)
        case .bottomHalf: (column, row, columns, rows) = (0, 1, 1, 2)
        case .leftThird: (column, row, columns, rows) = (0, 0, 3, 1)
        case .centerThird: (column, row, columns, rows) = (1, 0, 3, 1)
        case .rightThird: (column, row, columns, rows) = (2, 0, 3, 1)
        case .topThird: (column, row, columns, rows) = (0, 0, 1, 3)
        case .middleThird: (column, row, columns, rows) = (0, 1, 1, 3)
        case .bottomThird: (column, row, columns, rows) = (0, 2, 1, 3)
        case .topLeft: (column, row, columns, rows) = (0, 0, 2, 2)
        case .topRight: (column, row, columns, rows) = (1, 0, 2, 2)
        case .bottomLeft: (column, row, columns, rows) = (0, 1, 2, 2)
        case .bottomRight: (column, row, columns, rows) = (1, 1, 2, 2)
        case .maximize: (column, row, columns, rows) = (0, 0, 1, 1)
        }
        // Round boundaries, not widths, so odd-sized thirds meet exactly.
        let x = area.minX + (area.width * CGFloat(column) / CGFloat(columns)).rounded()
        let y = area.minY + (area.height * CGFloat(row) / CGFloat(rows)).rounded()
        let right = area.minX + (area.width * CGFloat(column + 1) / CGFloat(columns)).rounded()
        let bottom = area.minY + (area.height * CGFloat(row + 1) / CGFloat(rows)).rounded()
        return CGRect(x: x, y: y, width: right - x, height: bottom - y)
    }
}
