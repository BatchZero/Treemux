//
//  VTScreenBuffer.swift
//  Treemux
//
//  Screen grid + bounded scrollback ring buffer for one terminal screen
//  (primary or alternate) inside `VTEmulator`.
//

import Foundation

/// A single row of terminal cells plus soft-wrap metadata.
struct VTLine: Equatable, Sendable {
    var cells: [VTCell]
    /// True when this row wrapped onto the following row automatically (`DECAWM`),
    /// rather than ending at an explicit newline.
    var wrapped: Bool

    init(cols: Int, style: VTCellStyle = .default, wrapped: Bool = false) {
        self.cells = Array(repeating: VTCell.blank(style: style), count: max(1, cols))
        self.wrapped = wrapped
    }

    init(cells: [VTCell], wrapped: Bool = false) {
        self.cells = cells
        self.wrapped = wrapped
    }

    /// Trims trailing default-styled blanks, returning the effective end column.
    func trimmedLength() -> Int {
        var end = cells.count
        while end > 0 && cells[end - 1].isBlankDefault {
            end -= 1
        }
        return end
    }

    /// Plain UTF-8 text of the row without trailing default spaces.
    func plainText() -> String {
        let end = trimmedLength()
        if end == 0 { return "" }
        var out = ""
        out.reserveCapacity(end)
        for i in 0..<end {
            let cell = cells[i]
            if cell.width > 0 {
                out.append(cell.text)
            }
        }
        return out
    }

    mutating func resize(to cols: Int, fillStyle: VTCellStyle = .default) {
        let target = max(1, cols)
        if cells.count < target {
            cells.append(contentsOf: repeatElement(VTCell.blank(style: fillStyle), count: target - cells.count))
        } else if cells.count > target {
            cells.removeSubrange(target..<cells.count)
            // Avoid leaving a dangling leading half of a wide character at the right edge.
            if let last = cells.last, last.width == 2 {
                cells[target - 1] = VTCell.blank(style: last.style)
            }
        }
    }
}

/// Terminal screen grid, scroll region, cursor, and optional scrollback history.
struct VTScreenBuffer: Equatable, Sendable {
    static let defaultMaxScrollback = 10_000

    private(set) var rows: Int
    private(set) var cols: Int
    let maxScrollback: Int

    /// Active visible viewport rows (`lines.count == rows`).
    var lines: [VTLine]
    /// Scrollback history (oldest first, bounded by `maxScrollback`).
    /// Stored as a ring-like array with `scrollbackHead` for O(1) eviction.
    private var scrollbackStorage: [VTLine] = []
    private var scrollbackHead: Int = 0

    var cursorRow: Int = 0
    var cursorCol: Int = 0
    /// Delayed wrap state (VT100 xenl): set after writing to column `cols - 1`
    /// when auto-wrap is enabled; resolved on the next printable character.
    var pendingWrap: Bool = false

    /// Inclusive 0-based vertical scroll margins (`DECSTBM`).
    var scrollTop: Int = 0
    var scrollBottom: Int

    init(rows: Int, cols: Int, maxScrollback: Int = VTScreenBuffer.defaultMaxScrollback) {
        let r = max(1, rows)
        let c = max(1, cols)
        self.rows = r
        self.cols = c
        self.maxScrollback = max(0, maxScrollback)
        self.lines = (0..<r).map { _ in VTLine(cols: c) }
        self.scrollTop = 0
        self.scrollBottom = r - 1
    }

    var scrollbackCount: Int {
        scrollbackStorage.count - scrollbackHead
    }

    var scrollbackLines: [VTLine] {
        guard scrollbackHead < scrollbackStorage.count else { return [] }
        if scrollbackHead == 0 { return scrollbackStorage }
        return Array(scrollbackStorage[scrollbackHead...])
    }

    mutating func replaceScrollback(_ newLines: [VTLine]) {
        if maxScrollback == 0 {
            scrollbackStorage.removeAll(keepingCapacity: false)
            scrollbackHead = 0
            return
        }
        if newLines.count > maxScrollback {
            scrollbackStorage = Array(newLines.suffix(maxScrollback))
        } else {
            scrollbackStorage = newLines
        }
        scrollbackHead = 0
    }

    mutating func appendScrollback(_ line: VTLine) {
        guard maxScrollback > 0 else { return }
        scrollbackStorage.append(line)
        if scrollbackCount > maxScrollback {
            scrollbackHead += 1
            if scrollbackHead >= 1024 && scrollbackHead * 2 >= scrollbackStorage.count {
                scrollbackStorage.removeFirst(scrollbackHead)
                scrollbackHead = 0
            }
        }
    }

    mutating func clearScrollback() {
        scrollbackStorage.removeAll(keepingCapacity: false)
        scrollbackHead = 0
    }

    /// Resets the screen grid, scroll margins, and cursor without clearing scrollback.
    mutating func clearVisible(style: VTCellStyle = .default) {
        lines = (0..<rows).map { _ in VTLine(cols: cols, style: style) }
        cursorRow = 0
        cursorCol = 0
        pendingWrap = false
        scrollTop = 0
        scrollBottom = rows - 1
    }

    /// Resizes the active screen to `(newRows, newCols)`.
    /// When shrinking vertically on a primary screen (`maxScrollback > 0`), lines
    /// pushed off the top above the cursor are preserved in scrollback.
    mutating func resize(rows newRows: Int, cols newCols: Int) {
        let targetRows = max(1, newRows)
        let targetCols = max(1, newCols)
        if targetRows == rows && targetCols == cols { return }

        if targetCols != cols {
            for idx in lines.indices {
                lines[idx].resize(to: targetCols)
            }
            cols = targetCols
        }

        if targetRows > rows {
            let delta = targetRows - rows
            // Pull back lines from scrollback if available so growing the pane
            // reveals prior context, matching Ghostty / xterm behavior.
            if maxScrollback > 0 && scrollbackCount > 0 {
                let pull = min(delta, scrollbackCount)
                var pulled: [VTLine] = []
                pulled.reserveCapacity(pull)
                for _ in 0..<pull {
                    var line = scrollbackStorage.removeLast()
                    line.resize(to: targetCols)
                    pulled.append(line)
                }
                pulled.reverse()
                lines.insert(contentsOf: pulled, at: 0)
                cursorRow += pull
                let remaining = delta - pull
                if remaining > 0 {
                    lines.append(contentsOf: (0..<remaining).map { _ in VTLine(cols: targetCols) })
                }
            } else {
                lines.append(contentsOf: (0..<delta).map { _ in VTLine(cols: targetCols) })
            }
        } else if targetRows < rows {
            var excess = rows - targetRows
            // Drop trailing blank lines below the cursor first.
            while excess > 0 && lines.count - 1 > cursorRow && lines.last?.trimmedLength() == 0 {
                lines.removeLast()
                excess -= 1
            }
            // Push top lines into scrollback if cursor still needs room.
            if excess > 0 {
                let pushCount = min(excess, lines.count)
                for i in 0..<pushCount {
                    appendScrollback(lines[i])
                }
                lines.removeFirst(pushCount)
                cursorRow = max(0, cursorRow - pushCount)
            }
        }

        rows = targetRows
        while lines.count < rows {
            lines.append(VTLine(cols: targetCols))
        }
        if lines.count > rows {
            lines.removeLast(lines.count - rows)
        }
        scrollTop = 0
        scrollBottom = rows - 1
        cursorRow = min(max(0, cursorRow), rows - 1)
        cursorCol = min(max(0, cursorCol), cols - 1)
        pendingWrap = false
    }

    // MARK: - Cell writing & scrolling

    /// Clears a wide character pair if `col` lands on either half of a wide cell.
    mutating func clearWideOverlap(row: Int, col: Int, fillStyle: VTCellStyle) {
        guard row >= 0 && row < rows && col >= 0 && col < cols else { return }
        let cell = lines[row].cells[col]
        if cell.width == 0 && col > 0 {
            lines[row].cells[col - 1] = VTCell.blank(style: fillStyle)
            lines[row].cells[col] = VTCell.blank(style: fillStyle)
        } else if cell.width == 2 && col + 1 < cols {
            lines[row].cells[col] = VTCell.blank(style: fillStyle)
            lines[row].cells[col + 1] = VTCell.blank(style: fillStyle)
        }
    }

    /// Scrolls lines within `scrollTop...scrollBottom` upward by `count` rows.
    mutating func scrollUp(count: Int, fillStyle: VTCellStyle = .default) {
        guard count > 0, scrollTop <= scrollBottom, scrollBottom < rows else { return }
        let regionHeight = scrollBottom - scrollTop + 1
        let n = min(count, regionHeight)
        let fullScreenScroll = (scrollTop == 0 && scrollBottom == rows - 1)

        if fullScreenScroll && maxScrollback > 0 {
            for i in 0..<n {
                appendScrollback(lines[i])
            }
        }

        if n < regionHeight {
            for r in scrollTop...(scrollBottom - n) {
                lines[r] = lines[r + n]
            }
        }
        for r in (scrollBottom - n + 1)...scrollBottom {
            lines[r] = VTLine(cols: cols, style: fillStyle)
        }
    }

    /// Scrolls lines within `scrollTop...scrollBottom` downward by `count` rows.
    mutating func scrollDown(count: Int, fillStyle: VTCellStyle = .default) {
        guard count > 0, scrollTop <= scrollBottom, scrollBottom < rows else { return }
        let regionHeight = scrollBottom - scrollTop + 1
        let n = min(count, regionHeight)

        if n < regionHeight {
            for r in stride(from: scrollBottom, through: scrollTop + n, by: -1) {
                lines[r] = lines[r - n]
            }
        }
        for r in scrollTop..<(scrollTop + n) {
            lines[r] = VTLine(cols: cols, style: fillStyle)
        }
    }

    /// Linefeed / Index (`\n`, `ESC D`): moves cursor down, scrolling if at `scrollBottom`.
    mutating func index(fillStyle: VTCellStyle = .default) {
        pendingWrap = false
        if cursorRow == scrollBottom {
            scrollUp(count: 1, fillStyle: fillStyle)
        } else if cursorRow < rows - 1 {
            cursorRow += 1
        }
    }

    /// Reverse Index (`ESC M`): moves cursor up, scrolling down if at `scrollTop`.
    mutating func reverseIndex(fillStyle: VTCellStyle = .default) {
        pendingWrap = false
        if cursorRow == scrollTop {
            scrollDown(count: 1, fillStyle: fillStyle)
        } else if cursorRow > 0 {
            cursorRow -= 1
        }
    }

    /// Inserts `count` blank lines at `cursorRow` within the scroll region (`CSI Ps L`).
    mutating func insertLines(_ count: Int, fillStyle: VTCellStyle) {
        guard cursorRow >= scrollTop && cursorRow <= scrollBottom else { return }
        let savedTop = scrollTop
        scrollTop = cursorRow
        scrollDown(count: count, fillStyle: fillStyle)
        scrollTop = savedTop
        cursorCol = 0
        pendingWrap = false
    }

    /// Deletes `count` lines at `cursorRow` within the scroll region (`CSI Ps M`).
    mutating func deleteLines(_ count: Int, fillStyle: VTCellStyle) {
        guard cursorRow >= scrollTop && cursorRow <= scrollBottom else { return }
        let savedTop = scrollTop
        scrollTop = cursorRow
        scrollUp(count: count, fillStyle: fillStyle)
        scrollTop = savedTop
        cursorCol = 0
        pendingWrap = false
    }

    /// Inserts `count` blank characters at cursor, shifting remaining cells right (`CSI Ps @`).
    mutating func insertChars(_ count: Int, fillStyle: VTCellStyle) {
        guard count > 0 else { return }
        pendingWrap = false
        let n = min(count, cols - cursorCol)
        guard n > 0 else { return }
        clearWideOverlap(row: cursorRow, col: cursorCol, fillStyle: fillStyle)
        for c in stride(from: cols - 1, through: cursorCol + n, by: -1) {
            lines[cursorRow].cells[c] = lines[cursorRow].cells[c - n]
        }
        for c in cursorCol..<(cursorCol + n) {
            lines[cursorRow].cells[c] = VTCell.blank(style: fillStyle)
        }
        if lines[cursorRow].cells[cols - 1].width == 2 {
            lines[cursorRow].cells[cols - 1] = VTCell.blank(style: fillStyle)
        }
    }

    /// Deletes `count` characters at cursor, shifting remaining cells left (`CSI Ps P`).
    mutating func deleteChars(_ count: Int, fillStyle: VTCellStyle) {
        guard count > 0 else { return }
        pendingWrap = false
        let n = min(count, cols - cursorCol)
        guard n > 0 else { return }
        clearWideOverlap(row: cursorRow, col: cursorCol, fillStyle: fillStyle)
        if cursorCol + n < cols {
            clearWideOverlap(row: cursorRow, col: cursorCol + n, fillStyle: fillStyle)
            for c in cursorCol..<(cols - n) {
                lines[cursorRow].cells[c] = lines[cursorRow].cells[c + n]
            }
        }
        for c in (cols - n)..<cols {
            lines[cursorRow].cells[c] = VTCell.blank(style: fillStyle)
        }
    }

    /// Erases `count` characters starting at cursor without moving it (`CSI Ps X`).
    mutating func eraseChars(_ count: Int, fillStyle: VTCellStyle) {
        guard count > 0 else { return }
        pendingWrap = false
        let end = min(cols, cursorCol + count)
        guard cursorCol < end else { return }
        clearWideOverlap(row: cursorRow, col: cursorCol, fillStyle: fillStyle)
        if end < cols {
            clearWideOverlap(row: cursorRow, col: end, fillStyle: fillStyle)
        }
        for c in cursorCol..<end {
            lines[cursorRow].cells[c] = VTCell.blank(style: fillStyle)
        }
    }

    /// Erase in Display (`CSI Ps J`).
    mutating func eraseDisplay(mode: Int, fillStyle: VTCellStyle) {
        pendingWrap = false
        switch mode {
        case 0: // cursor to end of screen
            eraseLine(mode: 0, fillStyle: fillStyle)
            if cursorRow + 1 < rows {
                for r in (cursorRow + 1)..<rows {
                    lines[r] = VTLine(cols: cols, style: fillStyle)
                }
            }
        case 1: // start of screen to cursor
            if cursorRow > 0 {
                for r in 0..<cursorRow {
                    lines[r] = VTLine(cols: cols, style: fillStyle)
                }
            }
            eraseLine(mode: 1, fillStyle: fillStyle)
        case 2: // entire visible screen
            for r in 0..<rows {
                lines[r] = VTLine(cols: cols, style: fillStyle)
            }
        case 3: // clear scrollback buffer
            clearScrollback()
        default:
            break
        }
    }

    /// Erase in Line (`CSI Ps K`).
    mutating func eraseLine(mode: Int, fillStyle: VTCellStyle) {
        pendingWrap = false
        switch mode {
        case 0: // cursor to end of line
            clearWideOverlap(row: cursorRow, col: cursorCol, fillStyle: fillStyle)
            for c in cursorCol..<cols {
                lines[cursorRow].cells[c] = VTCell.blank(style: fillStyle)
            }
            lines[cursorRow].wrapped = false
        case 1: // start of line to cursor (inclusive)
            clearWideOverlap(row: cursorRow, col: cursorCol, fillStyle: fillStyle)
            for c in 0...cursorCol {
                lines[cursorRow].cells[c] = VTCell.blank(style: fillStyle)
            }
        case 2: // entire line
            lines[cursorRow] = VTLine(cols: cols, style: fillStyle)
        default:
            break
        }
    }

    /// Writes a printable scalar at the cursor, handling auto-wrap, insert mode,
    /// wide characters, and combining marks.
    mutating func putScalar(
        _ scalar: UnicodeScalar,
        style: VTCellStyle,
        hyperlinkID: UInt32,
        autoWrap: Bool,
        insertMode: Bool
    ) {
        let width = VTCharWidth.width(of: scalar)

        // Combining / zero-width mark attaches to the previously written cell.
        if width == 0 {
            let targetRow = cursorRow
            var targetCol = pendingWrap ? (cols - 1) : (cursorCol - 1)
            if targetCol >= 0 && targetCol < cols {
                if lines[targetRow].cells[targetCol].width == 0 && targetCol > 0 {
                    targetCol -= 1
                }
                if lines[targetRow].cells[targetCol].text.unicodeScalars.count < 16 {
                    lines[targetRow].cells[targetCol].text.unicodeScalars.append(scalar)
                }
            }
            return
        }

        let cellWidth = Int(width)
        if pendingWrap {
            if autoWrap {
                lines[cursorRow].wrapped = true
                cursorCol = 0
                index(fillStyle: style)
            } else {
                cursorCol = cols - 1
            }
            pendingWrap = false
        }

        // Wide character at the last column wraps onto the next row if autoWrap is on.
        if cellWidth == 2 && cursorCol == cols - 1 {
            if autoWrap && cols >= 2 {
                lines[cursorRow].cells[cursorCol] = VTCell.blank(style: style)
                lines[cursorRow].wrapped = true
                cursorCol = 0
                index(fillStyle: style)
            } else {
                return
            }
        }

        if insertMode {
            insertChars(cellWidth, fillStyle: style)
        }

        clearWideOverlap(row: cursorRow, col: cursorCol, fillStyle: style)
        if cellWidth == 2 && cursorCol + 1 < cols {
            clearWideOverlap(row: cursorRow, col: cursorCol + 1, fillStyle: style)
        }

        lines[cursorRow].cells[cursorCol] = VTCell(
            text: String(scalar),
            width: width,
            style: style,
            hyperlinkID: hyperlinkID
        )
        if cellWidth == 2 && cursorCol + 1 < cols {
            lines[cursorRow].cells[cursorCol + 1] = VTCell.wideContinuation(
                style: style,
                hyperlinkID: hyperlinkID
            )
        }

        let nextCol = cursorCol + cellWidth
        if nextCol >= cols {
            cursorCol = cols - 1
            pendingWrap = autoWrap
        } else {
            cursorCol = nextCol
        }
    }

    static func == (lhs: VTScreenBuffer, rhs: VTScreenBuffer) -> Bool {
        lhs.rows == rhs.rows
            && lhs.cols == rhs.cols
            && lhs.maxScrollback == rhs.maxScrollback
            && lhs.lines == rhs.lines
            && lhs.scrollbackLines == rhs.scrollbackLines
            && lhs.cursorRow == rhs.cursorRow
            && lhs.cursorCol == rhs.cursorCol
            && lhs.pendingWrap == rhs.pendingWrap
            && lhs.scrollTop == rhs.scrollTop
            && lhs.scrollBottom == rhs.scrollBottom
    }
}
