import CoreText
import UIKit

/// 모눈판 — 셀·머리글·고른 자리를 그린다. 틀 고정은 네 구역으로 나눠 그린다.
final class GridView: UIView {
    struct Cell: Equatable { var row: Int; var col: Int }

    var book: SheetBook
    private(set) var sheet = 0
    private(set) var info = ASSheetInfo()
    var zoom: CGFloat = 2.75 { didSet { images.removeAll(); clampScroll(); setNeedsDisplay(); onMove?() } }
    var dark = false { didSet { images.removeAll(); setNeedsDisplay() } }
    /// 엔진이 다시 계산하는 동안 먼저 보여 줄 값.
    var pending: [String: String] = [:] { didSet { setNeedsDisplay() } }
    private(set) var cursor = Cell(row: 1, col: 1)
    private(set) var anchor = Cell(row: 1, col: 1)
    /// 메모가 달린 칸(오른쪽 위 세모).
    var memoCells: [(cell: Cell, threaded: Bool, done: Bool)] = [] { didSet { setNeedsDisplay() } }
    /// 수식을 짓는 동안 가리키는 범위.
    var pointing: (Cell, Cell)? { didSet { setNeedsDisplay() } }
    var onMove: (() -> Void)?

    private var colX: [CGFloat] = [0], rowY: [CGFloat] = [0]
    private(set) var scroll = CGPoint.zero      // 틀 고정 밖에서 얼마나 내려왔나(시트 pt)
    private var images: [UInt32: CGImage] = [:]
    let headW: CGFloat = 74, headH: CGFloat = 38

    init(book: SheetBook) {
        self.book = book
        super.init(frame: .zero)
        isOpaque = true; contentMode = .redraw; backgroundColor = .white
    }
    required init?(coder: NSCoder) { fatalError("쓰지 않음") }
    override var canBecomeFocused: Bool { true }

    // MARK: 시트

    func show(sheet i: Int, keepPlace: Bool = false) {
        sheet = i
        info = book.sheetInfo(i) ?? ASSheetInfo()
        var cw: UnsafePointer<Float>?, rh: UnsafePointer<Float>?
        var nc: UInt32 = 0, nr: UInt32 = 0
        colX = [0]; rowY = [0]
        if as_sheet_axes(book.ptr, UInt32(i), &cw, &nc, &rh, &nr) {
            if let cw { for k in 0..<Int(nc) { colX.append(colX[k] + CGFloat(max(0, cw[k]))) } }
            if let rh { for k in 0..<Int(nr) { rowY.append(rowY[k] + CGFloat(max(0, rh[k]))) } }
        }
        images.removeAll()
        if !keepPlace {
            cursor = Cell(row: 1, col: 1); anchor = cursor; scroll = .zero
        } else { cursor = clamp(cursor); anchor = clamp(anchor) }
        clampScroll(); setNeedsDisplay(); onMove?()
    }
    func swap(_ b: SheetBook) { book = b; show(sheet: min(sheet, b.sheetCount - 1), keepPlace: true) }

    var rows: Int { max(1, rowY.count - 1) }
    var cols: Int { max(1, colX.count - 1) }
    private var fr: Int { info.is_frozen ? min(Int(info.freeze_rows), rows - 1) : 0 }
    private var fc: Int { info.is_frozen ? min(Int(info.freeze_cols), cols - 1) : 0 }
    private func clamp(_ c: Cell) -> Cell { Cell(row: min(max(1, c.row), rows), col: min(max(1, c.col), cols)) }

    var selection: (rows: ClosedRange<Int>, cols: ClosedRange<Int>) {
        var r0 = min(cursor.row, anchor.row), r1 = max(cursor.row, anchor.row), c0 = min(cursor.col, anchor.col), c1 = max(cursor.col, anchor.col)
        if cursor == anchor, let m = merge(cursor) { r0 = m.0.row; r1 = m.1.row; c0 = m.0.col; c1 = m.1.col }
        return (r0...r1, c0...c1)
    }
    func merge(_ c: Cell) -> (Cell, Cell)? {
        guard let i = book.cellInfo(sheet: sheet, row: c.row, col: c.col), i.merge_start_row > 0, i.merge_end_row > i.merge_start_row || i.merge_end_col > i.merge_start_col else { return nil }
        return (Cell(row: Int(i.merge_start_row), col: Int(i.merge_start_col)), clamp(Cell(row: Int(i.merge_end_row), col: Int(i.merge_end_col))))
    }

    /// 값 대신 수식을 보일 때, 그 칸의 수식.
    var formula: ((Int, Int) -> String?)? { didSet { setNeedsDisplay() } }
    /// 고른 개체(그림·차트·글상자)의 자리(시트 pt).
    var object: CGRect? { didSet { setNeedsDisplay() } }
    var axes: Workbook.Axes { .init(x: colX.map(Double.init), y: rowY.map(Double.init)) }
    /// 화면의 점 → 시트 pt.
    func sheetPoint(_ p: CGPoint) -> CGPoint { let x = (p.x - headW) / zoom, y = (p.y - headH) / zoom; return CGPoint(x: x < frozenW ? x : x + scroll.x, y: y < frozenH ? y : y + scroll.y) }
    /// 지금 보이는 가운데(새 개체를 놓을 자리)와 고른 칸의 오른쪽.
    var visibleOrigin: CGPoint { CGPoint(x: frozenW + scroll.x, y: frozenH + scroll.y) }
    var origin: CGPoint { CGPoint(x: colX[min(selection.cols.upperBound, cols)], y: rowY[selection.rows.lowerBound - 1]) }

    // MARK: 좌표

    private var frozenW: CGFloat { colX[fc] }
    private var frozenH: CGFloat { rowY[fr] }
    private func sx(_ x: CGFloat, frozen: Bool) -> CGFloat { headW + (frozen ? x : x - scroll.x) * zoom }
    private func sy(_ y: CGFloat, frozen: Bool) -> CGFloat { headH + (frozen ? y : y - scroll.y) * zoom }
    func rect(_ a: Cell, _ b: Cell) -> CGRect {
        let x0 = sx(colX[a.col - 1], frozen: a.col <= fc), x1 = sx(colX[min(b.col, cols)], frozen: b.col <= fc)
        let y0 = sy(rowY[a.row - 1], frozen: a.row <= fr), y1 = sy(rowY[min(b.row, rows)], frozen: b.row <= fr)
        return CGRect(x: x0, y: y0, width: max(0, x1 - x0), height: max(0, y1 - y0))
    }
    /// 시트 자리의 사각형이 화면에서 놓인 곳(sheetPoint 의 반대).
    func viewRect(_ o: CGRect) -> CGRect {
        CGRect(x: sx(o.minX, frozen: o.minX < frozenW), y: sy(o.minY, frozen: o.minY < frozenH), width: o.width * zoom, height: o.height * zoom)
    }
    /// 바로 옆에 붙은 숨긴 줄까지. 숨긴 줄은 고를 수 없으므로 '숨긴 행·열 보이기'가 이것을 쓴다.
    private func reach(_ r: ClosedRange<Int>, _ edge: [CGFloat], _ n: Int) -> ClosedRange<Int> {
        var lo = r.lowerBound, hi = min(n, r.upperBound)
        while lo > 1, lo - 1 < edge.count, edge[lo - 1] == edge[lo - 2] { lo -= 1 }
        while hi < n, hi + 1 < edge.count, edge[hi + 1] == edge[hi] { hi += 1 }
        return lo...max(lo, hi)
    }
    func rowsWithHidden(_ r: ClosedRange<Int>) -> ClosedRange<Int> { reach(r, rowY, rows) }
    func colsWithHidden(_ r: ClosedRange<Int>) -> ClosedRange<Int> { reach(r, colX, cols) }
    var cursorRect: CGRect { let m = merge(cursor) ?? (cursor, cursor); return rect(m.0, m.1) }
    private static func find(_ a: [CGFloat], _ v: CGFloat) -> Int {
        // a[k-1] <= v < a[k] 인 k. 너비 0(숨긴 줄)은 건너뛴다.
        var lo = 0, hi = a.count - 1
        while lo < hi { let m = (lo + hi) / 2; if a[m] <= v { lo = m + 1 } else { hi = m } }
        return min(max(1, lo), max(1, a.count - 1))
    }
    func cell(at p: CGPoint) -> Cell? {
        guard p.x >= headW, p.y >= headH else { return nil }
        let x = (p.x - headW) / zoom, y = (p.y - headH) / zoom
        return Cell(row: Self.find(rowY, y < frozenH ? y : y + scroll.y), col: Self.find(colX, x < frozenW ? x : x + scroll.x))
    }
    /// 머리글을 눌렀는가: (행 번호 또는 nil, 열 번호 또는 nil).
    func header(at p: CGPoint) -> (row: Int?, col: Int?)? {
        guard p.x < headW || p.y < headH else { return nil }
        let q = CGPoint(x: max(p.x, headW), y: max(p.y, headH))
        guard let c = cell(at: q) else { return nil }
        if p.x < headW && p.y < headH { return (nil, nil) }
        return p.x < headW ? (c.row, nil) : (nil, c.col)
    }

    private func clampScroll() {
        let vw = max(10, (bounds.width - headW) / zoom - frozenW), vh = max(10, (bounds.height - headH) / zoom - frozenH)
        scroll.x = min(max(0, scroll.x), max(0, (colX.last ?? 0) - frozenW - vw)); scroll.y = min(max(0, scroll.y), max(0, (rowY.last ?? 0) - frozenH - vh))
    }
    override func layoutSubviews() { super.layoutSubviews(); clampScroll() }
    func scroll(dx: CGFloat, dy: CGFloat) { scroll.x += dx / zoom; scroll.y += dy / zoom; clampScroll(); setNeedsDisplay(); onMove?() }

    func reveal(_ c: Cell? = nil) {
        let c = c ?? cursor
        let vw = (bounds.width - headW) / zoom - frozenW, vh = (bounds.height - headH) / zoom - frozenH
        guard vw > 0, vh > 0 else { return }
        if c.col > fc {
            let a = colX[c.col - 1] - frozenW, b = colX[c.col] - frozenW
            if a < scroll.x { scroll.x = a } else if b > scroll.x + vw { scroll.x = min(a, b - vw + 6) }
        }
        if c.row > fr {
            let a = rowY[c.row - 1] - frozenH, b = rowY[c.row] - frozenH
            if a < scroll.y { scroll.y = a } else if b > scroll.y + vh { scroll.y = min(a, b - vh + 6) }
        }
        clampScroll()
    }

    // MARK: 커서

    func select(_ c: Cell, extend: Bool = false, show: Bool = true) {
        cursor = clamp(c)
        if !extend { anchor = cursor }
        if show { reveal() }
        setNeedsDisplay(); onMove?()
    }
    func select(rows r: ClosedRange<Int>, cols c: ClosedRange<Int>) {
        anchor = clamp(Cell(row: r.lowerBound, col: c.lowerBound)); cursor = clamp(Cell(row: r.upperBound, col: c.upperBound))
        setNeedsDisplay(); onMove?()
    }
    func move(_ dr: Int, _ dc: Int, extend: Bool) {
        var c = cursor
        // 합친 칸에서는 그 칸의 끝에서 출발한다.
        if let m = merge(c), !extend { if dr > 0 { c.row = m.1.row }; if dr < 0 { c.row = m.0.row }; if dc > 0 { c.col = m.1.col }; if dc < 0 { c.col = m.0.col } }
        var n = clamp(Cell(row: c.row + dr, col: c.col + dc))
        // 숨긴 줄은 건너뛴다.
        while n.row > 1, n.row < rows, dr != 0, rowY[n.row] - rowY[n.row - 1] < 0.1 { n.row += dr > 0 ? 1 : -1 }
        while n.col > 1, n.col < cols, dc != 0, colX[n.col] - colX[n.col - 1] < 0.1 { n.col += dc > 0 ? 1 : -1 }
        select(n, extend: extend)
    }
    private func filled(_ c: Cell) -> Bool { (book.cellInfo(sheet: sheet, row: c.row, col: c.col).map { $0.kind != 0 }) ?? false }
    /// Ctrl+방향키: 자료의 끝으로.
    func jump(_ dr: Int, _ dc: Int, extend: Bool) {
        var c = cursor
        func ok(_ x: Cell) -> Bool { x.row >= 1 && x.col >= 1 && x.row <= rows && x.col <= cols }
        func step(_ x: Cell) -> Cell { Cell(row: x.row + dr, col: x.col + dc) }
        let used = Cell(row: max(1, Int(info.row_count)), col: max(1, Int(info.col_count)))
        let inBlock = filled(c) && ok(step(c)) && filled(step(c))
        if inBlock { while ok(step(c)), filled(step(c)) { c = step(c) } }
        else {
            c = step(c)
            while ok(c), !filled(c) {
                if dr > 0 && c.row >= used.row || dc > 0 && c.col >= used.col { c = Cell(row: dr > 0 ? used.row : c.row, col: dc > 0 ? used.col : c.col); break }
                c = step(c)
            }
        }
        select(clamp(c), extend: extend)
    }
    func page(_ d: Int, extend: Bool) {
        let vh = (bounds.height - headH) / zoom - frozenH
        let y = rowY[cursor.row - 1] + CGFloat(d) * vh * 0.9
        scroll.y += CGFloat(d) * vh * 0.9
        clampScroll()
        select(Cell(row: Self.find(rowY, max(0, y)), col: cursor.col), extend: extend)
    }
    var lastUsed: Cell { Cell(row: max(1, Int(info.row_count)), col: max(1, Int(info.col_count))) }

    // MARK: 그리기

    override func draw(_ dirty: CGRect) {
        guard let c = UIGraphicsGetCurrentContext() else { return }
        let t = CACurrentMediaTime()
        let pal = SheetPalette(isDark: dark, isChartOverlay: false, textWeight: 1, minFont14: false, zoom: zoom)
        c.setFillColor(pal.canvasBackground.cgColor); c.fill(bounds)
        let fw = frozenW * zoom, fh = frozenH * zoom
        let bodyX = headW + fw, bodyY = headH + fh
        let quads: [(screen: CGRect, origin: CGPoint, top: Bool, left: Bool)] = [
            (CGRect(x: bodyX, y: bodyY, width: bounds.width - bodyX, height: bounds.height - bodyY), CGPoint(x: frozenW + scroll.x, y: frozenH + scroll.y), false, false),
            (CGRect(x: bodyX, y: headH, width: bounds.width - bodyX, height: fh), CGPoint(x: frozenW + scroll.x, y: 0), true, false),
            (CGRect(x: headW, y: bodyY, width: fw, height: bounds.height - bodyY), CGPoint(x: 0, y: frozenH + scroll.y), false, true),
            (CGRect(x: headW, y: headH, width: fw, height: fh), .zero, true, true)]
        for q in quads where q.screen.width > 1 && q.screen.height > 1 {
            c.saveGState(); c.clip(to: q.screen)
            c.translateBy(x: q.screen.minX, y: q.screen.minY); c.scaleBy(x: zoom, y: zoom); c.translateBy(x: -q.origin.x, y: -q.origin.y)
            let w = q.screen.width / zoom, h = q.screen.height / zoom
            if let dl = as_tile(book.ptr, UInt32(sheet), Float(q.origin.x), Float(q.origin.y), Float(w), Float(h), Float(zoom)) {
                SheetPainter.drawCommands(c, dl, pal); as_drawlist_free(dl)
            }
            if let f = formula { drawFormulas(c, pal, CGRect(origin: q.origin, size: CGSize(width: w, height: h)), f) }
            drawPending(c, pal)
            drawOverlays(c, CGRect(origin: q.origin, size: CGSize(width: w, height: h)), top: q.top, left: q.left, pal)
            if let o = object {
                c.setStrokeColor(Theme.rgb(0xFF8A00).cgColor); c.setLineWidth(4 / zoom); c.stroke(o)
                c.setFillColor(Theme.rgb(0xFF8A00).cgColor); for x in [o.minX, o.maxX] { for y in [o.minY, o.maxY] { c.fill(CGRect(x: x - 5 / zoom, y: y - 5 / zoom, width: 10 / zoom, height: 10 / zoom)) } }
            }
            c.restoreGState()
            c.saveGState(); c.clip(to: q.screen); drawMemos(c, q.screen); drawSelection(c, pal); c.restoreGState()
        }
        if fr > 0 { c.setFillColor(pal.dividerColor.cgColor); c.fill(CGRect(x: headW, y: bodyY - 1, width: bounds.width, height: 2)) }
        if fc > 0 { c.setFillColor(pal.dividerColor.cgColor); c.fill(CGRect(x: bodyX - 1, y: headH, width: 2, height: bounds.height)) }
        drawHeaders(c, pal)
        let ms = (CACurrentMediaTime() - t) * 1000
        if ms > 90 { DiagLog.debug(.render, "grid slow", detail: "ms=\(Int(ms)) zoom=\(zoom)") }
    }

    private func drawFormulas(_ c: CGContext, _ pal: SheetPalette, _ view: CGRect, _ f: (Int, Int) -> String?) {
        let r0 = max(1, Self.find(rowY, view.minY)), r1 = min(lastUsed.row, Self.find(rowY, view.maxY) + 1), c0 = max(1, Self.find(colX, view.minX)), c1 = min(lastUsed.col, Self.find(colX, view.maxX) + 1)
        guard r0 <= r1, c0 <= c1 else { return }
        var l: [String: String] = [:]
        for r in r0...r1 { for q in c0...c1 { if let t = f(r, q) { l[CellRef.name(r, q)] = t } } }
        drawTexts(c, pal, l)
    }
    private func drawPending(_ c: CGContext, _ pal: SheetPalette) { drawTexts(c, pal, pending) }
    private func drawTexts(_ c: CGContext, _ pal: SheetPalette, _ list: [String: String]) {
        for (k, v) in list {
            guard let p = CellRef.parse(k), p.row <= rows, p.col <= cols else { continue }
            let r = CGRect(x: colX[p.col - 1], y: rowY[p.row - 1], width: colX[p.col] - colX[p.col - 1], height: rowY[p.row] - rowY[p.row - 1]).insetBy(dx: 0.5, dy: 0.5)
            c.setFillColor(pal.canvasBackground.cgColor); c.fill(r)
            c.saveGState(); c.clip(to: r); c.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
            let s = NSAttributedString(string: v, attributes: [.init(kCTFontAttributeName as String): UIFont.systemFont(ofSize: 11, weight: .semibold) as CTFont, .init(kCTForegroundColorAttributeName as String): UIColor.gray.cgColor])
            c.textPosition = CGPoint(x: r.minX + 2, y: r.maxY - 3.5); CTLineDraw(CTLineCreateWithAttributedString(s), c)
            c.restoreGState()
        }
    }

    private func drawOverlays(_ c: CGContext, _ view: CGRect, top: Bool, left: Bool, _ pal: SheetPalette) {
        let n = min(as_sheet_overlay_count(book.ptr, UInt32(sheet)), 200)
        for i in 0..<n {
            var o = ASOverlayInfo()
            guard as_sheet_overlay_info(book.ptr, UInt32(sheet), i, &o), (Int(o.start_row) <= fr) == top, (Int(o.start_col) <= fc) == left else { continue }
            let f = CGRect(x: CGFloat(o.frame_pt.x), y: CGFloat(o.frame_pt.y), width: CGFloat(o.frame_pt.w), height: CGFloat(o.frame_pt.h))
            guard f.width > 0.5, f.height > 0.5, f.width < 1e6, f.height < 1e6, f.intersects(view) else { continue }
            if images[i] == nil {
                images[i] = SheetPainter.drawOverlay(book: book, sheet: UInt32(sheet), index: i, info: o, screenSize: CGSize(width: f.width * zoom, height: f.height * zoom), screenScale: 2, palette: pal.forChartOverlay())
            }
            guard let img = images[i] else { continue }
            c.saveGState()
            c.translateBy(x: f.midX, y: f.midY); c.rotate(by: CGFloat(o.rotation_deg) * .pi / 180); c.scaleBy(x: 1, y: -1)
            c.interpolationQuality = .high
            c.draw(img, in: CGRect(x: -f.width / 2, y: -f.height / 2, width: f.width, height: f.height))
            c.restoreGState()
        }
    }

    private func drawMemos(_ c: CGContext, _ view: CGRect) {
        for m in memoCells where m.cell.row <= rows && m.cell.col <= cols {
            let g = merge(m.cell) ?? (m.cell, m.cell), r = rect(g.0, g.1)
            guard r.width > 2, r.intersects(view) else { continue }
            let k = min(18, r.height * 0.45)
            c.setFillColor(Theme.rgb(m.done ? 0x9A9AA5 : m.threaded ? 0x7A3EB1 : 0xD93025).cgColor)
            c.move(to: CGPoint(x: r.maxX - k, y: r.minY)); c.addLine(to: CGPoint(x: r.maxX, y: r.minY)); c.addLine(to: CGPoint(x: r.maxX, y: r.minY + k)); c.closePath(); c.fillPath()
        }
    }

    private func drawSelection(_ c: CGContext, _ pal: SheetPalette) {
        let s = selection
        let r = rect(Cell(row: s.rows.lowerBound, col: s.cols.lowerBound), Cell(row: s.rows.upperBound, col: s.cols.upperBound))
        // 십자 강조: 3m 떨어져서도 어느 행·열인지 보이게.
        c.setFillColor(pal.crossHairColor.cgColor)
        c.fill(CGRect(x: headW, y: r.minY, width: r.minX - headW, height: r.height)); c.fill(CGRect(x: r.maxX, y: r.minY, width: bounds.width, height: r.height))
        c.fill(CGRect(x: r.minX, y: headH, width: r.width, height: r.minY - headH)); c.fill(CGRect(x: r.minX, y: r.maxY, width: r.width, height: bounds.height))
        let strong = Theme.rgb(dark ? 0x4FD39A : 0x0E7A4E)
        if s.rows.count * s.cols.count > 1, merge(cursor) == nil || cursor != anchor { c.setFillColor(strong.withAlphaComponent(0.16).cgColor); c.fill(r) }
        c.setStrokeColor(strong.cgColor); c.setLineWidth(4); c.stroke(r.insetBy(dx: 1, dy: 1))
        c.setFillColor(strong.cgColor); c.fill(CGRect(x: r.maxX - 7, y: r.maxY - 7, width: 11, height: 11))
        if let (a, b) = pointing {
            let q = rect(Cell(row: min(a.row, b.row), col: min(a.col, b.col)), Cell(row: max(a.row, b.row), col: max(a.col, b.col)))
            c.setStrokeColor(Theme.rgb(0x2F6FED).cgColor); c.setLineWidth(4); c.setLineDash(phase: 0, lengths: [12, 7]); c.stroke(q.insetBy(dx: 2, dy: 2)); c.setLineDash(phase: 0, lengths: [])
        }
    }

    private func drawHeaders(_ c: CGContext, _ pal: SheetPalette) {
        c.setFillColor(pal.headerBackground.cgColor)
        c.fill(CGRect(x: 0, y: 0, width: bounds.width, height: headH)); c.fill(CGRect(x: 0, y: 0, width: headW, height: bounds.height))
        c.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        let s = selection
        func label(_ t: String, _ r: CGRect, _ on: Bool, clip: CGRect) {
            c.saveGState(); c.clip(to: clip)
            if on { c.setFillColor(Theme.accent.cgColor); c.fill(r) }
            c.setStrokeColor(pal.headerBorder.cgColor); c.setLineWidth(1); c.stroke(r)
            let l = CTLineCreateWithAttributedString(NSAttributedString(string: t, attributes: [.init(kCTFontAttributeName as String): UIFont.systemFont(ofSize: 21, weight: on ? .heavy : .semibold) as CTFont,
                                                                                               .init(kCTForegroundColorAttributeName as String): (on ? Theme.ink : pal.headerText).cgColor]))
            let w = CGFloat(CTLineGetTypographicBounds(l, nil, nil, nil))
            c.textPosition = CGPoint(x: r.midX - w / 2, y: r.midY + 7.5); CTLineDraw(l, c)
            c.restoreGState()
        }
        func walkCols(_ from: Int, _ to: Int, frozen: Bool, clip: CGRect) {
            guard from <= to else { return }
            for k in from...to {
                let x0 = sx(colX[k - 1], frozen: frozen), x1 = sx(colX[k], frozen: frozen)
                if x0 > bounds.width { break }
                if x1 > headW, x1 - x0 > 0.5 { label(CellRef.letters(k), CGRect(x: x0, y: 0, width: x1 - x0, height: headH), s.cols.contains(k), clip: clip) }
            }
        }
        func walkRows(_ from: Int, _ to: Int, frozen: Bool, clip: CGRect) {
            guard from <= to else { return }
            for k in from...to {
                let y0 = sy(rowY[k - 1], frozen: frozen), y1 = sy(rowY[k], frozen: frozen)
                if y0 > bounds.height { break }
                if y1 > headH, y1 - y0 > 0.5 { label(String(k), CGRect(x: 0, y: y0, width: headW, height: y1 - y0), s.rows.contains(k), clip: clip) }
            }
        }
        let bx = headW + frozenW * zoom, by = headH + frozenH * zoom
        walkCols(max(fc + 1, Self.find(colX, frozenW + scroll.x)), cols, frozen: false, clip: CGRect(x: bx, y: 0, width: bounds.width, height: headH))
        walkCols(1, fc, frozen: true, clip: CGRect(x: headW, y: 0, width: bx - headW, height: headH))
        walkRows(max(fr + 1, Self.find(rowY, frozenH + scroll.y)), rows, frozen: false, clip: CGRect(x: 0, y: by, width: headW, height: bounds.height))
        walkRows(1, fr, frozen: true, clip: CGRect(x: 0, y: headH, width: headW, height: by - headH))
        c.setFillColor(pal.headerBackground.cgColor); c.fill(CGRect(x: 0, y: 0, width: headW, height: headH))
        c.setStrokeColor(pal.headerBorder.cgColor); c.stroke(CGRect(x: 0, y: 0, width: headW, height: headH))
    }
}

/// 아래쪽 시트 이름표.
final class SheetTabs: UIView {
    struct Tab { let index: Int; let name: String; let color: UIColor? }
    var tabs: [Tab] = [] { didSet { setNeedsDisplay() } }
    var active = 0 { didSet { setNeedsDisplay() } }
    private var frames: [(Int, CGRect)] = []
    override init(frame: CGRect) { super.init(frame: frame); backgroundColor = Theme.panel; contentMode = .redraw }
    required init?(coder: NSCoder) { fatalError("쓰지 않음") }
    func hit(_ p: CGPoint) -> Int? { frames.first { $0.1.contains(p) }?.0 }
    override func draw(_ rect: CGRect) {
        var sizes: [CGFloat] = []
        let font = { (on: Bool) in Theme.font(22, on ? .heavy : .semibold) }
        for t in tabs { sizes.append(ceil((t.name as NSString).size(withAttributes: [.font: font(t.index == active)]).width) + 44) }
        // 고른 시트가 늘 보이게 왼쪽으로 민다.
        var x: CGFloat = 40
        if let k = tabs.firstIndex(where: { $0.index == active }) {
            let end = 40 + sizes[0...k].reduce(0, +) + CGFloat(k) * 6
            if end > bounds.width - 60 { x -= end - bounds.width + 60 }
        }
        frames = []
        for (t, w) in zip(tabs, sizes) {
            let on = t.index == active, r = CGRect(x: x, y: 0, width: w, height: bounds.height - (on ? 0 : 6))
            (on ? Theme.accent : Theme.raised).setFill(); UIRectFill(r)
            if let c = t.color { c.setFill(); UIRectFill(CGRect(x: r.minX, y: r.maxY - 5, width: r.width, height: 5)) }
            (t.name as NSString).draw(at: CGPoint(x: r.minX + 22, y: r.midY - 14), withAttributes: [.font: font(on), .foregroundColor: on ? Theme.ink : Theme.text])
            frames.append((t.index, r)); x += w + 6
        }
    }
}
