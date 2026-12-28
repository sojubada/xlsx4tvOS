import CoreText
import UIKit

/// 엑셀 시트의 인쇄. 파일에 적힌 인쇄 영역·방향·여백·제목 행을 따르고, 정해 둔 배율이 없으면 폭에 맞춘다.
final class SheetPrint: PrintSource {
    var choices: [PrintChoice]
    let wanted: CGSize?
    private let book: SheetBook, sheet: Int, sheets: [(index: Int, setup: SheetPrintSetup)], selection: SheetPrintSetup.Area?, file: String
    static let most = 1000

    init(book: SheetBook, sheet: Int, sheets: [(Int, SheetPrintSetup)], selection: SheetPrintSetup.Area?, file: String = "") {
        self.file = file; self.book = book; self.sheet = sheet; self.sheets = sheets.map { (index: $0.0, setup: $0.1) }; self.selection = selection
        let me = sheets.first { $0.0 == sheet }?.1 ?? SheetPrintSetup()
        wanted = me.paperSize.map { CGSize(width: $0.0, height: $0.1) }
        var what = ["이 시트", "모든 시트 (\(sheets.count)개)"]
        if let s = selection { what.append("고른 칸 \(CellRef.name(s.rows.lowerBound, s.cols.lowerBound)):\(CellRef.name(s.rows.upperBound, s.cols.upperBound))") }
        choices = [PrintChoice(id: "what", icon: "ic.fl.tabs", title: "인쇄할 것", items: what, at: 0),
                   PrintChoice(id: "fit", icon: "ic.pg.fitpage", title: "맞춤", items: ["폭에 맞춤", "파일 설정대로", "한 쪽에 모두"], at: me.hasScale ? 1 : 0),
                   PrintChoice(id: "turn", icon: "ic.fl.template", title: "방향", items: ["자동", "세로", "가로"], at: 0),
                   PrintChoice(id: "grid", icon: "ic.tb.border", title: "눈금선", items: ["빼고 인쇄", "넣어 인쇄"], at: me.gridLines ? 1 : 0)]
    }
    private func at(_ id: String) -> Int { choices.first { $0.id == id }?.at ?? 0 }

    func plan(_ paper: PrintPaper) -> () throws -> [PrintPage] {
        let what = at("what"), mode: SheetPaging.Mode = [.width, .file, .whole][at("fit")], turn = at("turn"), grid = at("grid") == 1
        let list = what == 1 ? sheets : sheets.filter { $0.index == sheet }, pick = what == 2 ? selection : nil, book = self.book, file = self.file
        return {
            var out: [(size: CGSize, setup: SheetPrintSetup, sheet: String, draw: (CGContext) -> Void)] = []
            for s in list {
                let a = Axes(book, s.index)
                let areas = pick.map { [$0] } ?? (s.setup.areas.isEmpty ? a.used.map { [$0] } ?? [] : s.setup.areas)
                for raw in areas {
                    guard let area = a.clamp(raw) else { continue }
                    let set = s.setup, w = area.cols.reduce(0) { $0 + a.width($1) }, h = area.rows.reduce(0) { $0 + a.height($1) }
                    let m = (l: max(18, set.left), t: max(18, set.top), r: max(18, set.right), b: max(18, set.bottom))
                    let land = turn == 0 ? set.landscape ?? (w > h && w > paper.width - m.l - m.r) : turn == 2
                    let size = land ? CGSize(width: paper.height, height: paper.width) : CGSize(width: paper.width, height: paper.height)
                    let iw = Double(size.width) - m.l - m.r, ih = Double(size.height) - m.t - m.b
                    let pages = SheetPaging.pages(area, setup: set, mode: mode, width: iw, height: ih, colWidth: a.width, rowHeight: a.height)
                    for p in pages {
                        // 인쇄 영역을 정하지 않은 시트의 빈 쪽은 엑셀처럼 건너뛴다.
                        if pick == nil, set.areas.isEmpty, pages.count > 1, a.blank(p.area) { continue }
                        guard out.count < Self.most else { throw ZipError("쪽이 너무 많습니다(\(Self.most)쪽 넘음). 인쇄할 칸을 골라 ‘고른 칸’으로 인쇄해 주십시오.") }
                        out.append((size, set, book.sheetInfo(s.index).map { sheetString($0.name) } ?? "", { c in a.draw(c, p, setup: set, margins: (m.l, m.t), inner: (iw, ih), grid: grid) }))
                    }
                }
            }
            if out.isEmpty { throw ZipError("인쇄할 내용이 없습니다") }
            let n = out.count
            return out.enumerated().map { i, o in PrintPage(size: o.size) { c in o.draw(c); Self.edges(c, o.size, o.setup, page: i + 1, of: n, sheet: o.sheet, file: file) } }
        }
    }
    /// 머리글·바닥글.
    private static func edges(_ c: CGContext, _ size: CGSize, _ s: SheetPrintSetup, page: Int, of n: Int, sheet: String, file: String) {
        for (t, top) in [(s.header, true), (s.footer, false)] where !t.isEmpty {
            let p = HeaderFooter.parts(t, page: page, of: n, sheet: sheet, file: file)
            for (k, x) in [p.left, p.center, p.right].enumerated() where !x.isEmpty {
                for (row, line) in x.components(separatedBy: "\n").enumerated() {
                    let l = CTLineCreateWithAttributedString(NSAttributedString(string: line, attributes: [.init(kCTFontAttributeName as String): UIFont.systemFont(ofSize: 10) as CTFont, .init(kCTForegroundColorAttributeName as String): UIColor.black.cgColor]))
                    let w = CGFloat(CTLineGetTypographicBounds(l, nil, nil, nil)), left = CGFloat(max(18, s.left)), right = size.width - CGFloat(max(18, s.right))
                    let x = k == 0 ? left : k == 1 ? (left + right - w) / 2 : right - w
                    let y = top ? CGFloat(max(12, s.headerAt)) + 10 + CGFloat(row) * 12 : size.height - CGFloat(max(12, s.footerAt)) + CGFloat(row) * 12
                    c.saveGState(); c.textMatrix = CGAffineTransform(scaleX: 1, y: -1); c.textPosition = CGPoint(x: x, y: y); CTLineDraw(l, c); c.restoreGState()
                }
            }
        }
    }

    /// 한 시트의 줄 자리와 그리기.
    private final class Axes {
        let book: SheetBook, sheet: Int
        private var x: [Double] = [0], y: [Double] = [0]
        private var overlays: [(info: ASOverlayInfo, index: UInt32, frame: CGRect)] = []
        private var images: [UInt32: CGImage] = [:]
        private let pal = SheetPalette(isDark: false, isChartOverlay: false, textWeight: 0, minFont14: false, zoom: 1)
        let used: SheetPrintSetup.Area?

        init(_ b: SheetBook, _ s: Int) {
            book = b; sheet = s
            var cw: UnsafePointer<Float>?, rh: UnsafePointer<Float>?, nc: UInt32 = 0, nr: UInt32 = 0
            if as_sheet_axes(b.ptr, UInt32(s), &cw, &nc, &rh, &nr) {
                if let cw { for k in 0..<Int(nc) { x.append(x[k] + Double(max(0, cw[k]))) } }
                if let rh { for k in 0..<Int(nr) { y.append(y[k] + Double(max(0, rh[k]))) } }
            }
            let i = b.sheetInfo(s)
            var r = Int(i?.row_count ?? 0), c = Int(i?.col_count ?? 0)
            for k in 0..<min(as_sheet_overlay_count(b.ptr, UInt32(s)), 200) {
                var o = ASOverlayInfo()
                guard as_sheet_overlay_info(b.ptr, UInt32(s), k, &o) else { continue }
                let f = CGRect(x: CGFloat(o.frame_pt.x), y: CGFloat(o.frame_pt.y), width: CGFloat(o.frame_pt.w), height: CGFloat(o.frame_pt.h))
                guard f.width > 0.5, f.height > 0.5, f.width < 1e6, f.height < 1e6 else { continue }
                overlays.append((o, k, f))
                r = max(r, y.firstIndex { $0 >= Double(f.maxY) } ?? y.count - 1); c = max(c, x.firstIndex { $0 >= Double(f.maxX) } ?? x.count - 1)
            }
            r = min(r, y.count - 1); c = min(c, x.count - 1)
            used = r > 0 && c > 0 ? .init(rows: 1...r, cols: 1...c) : nil
        }
        func width(_ i: Int) -> Double { i > 0 && i < x.count ? x[i] - x[i - 1] : 0 }
        func height(_ i: Int) -> Double { i > 0 && i < y.count ? y[i] - y[i - 1] : 0 }
        /// 인쇄 영역이 열 전체("A:D")처럼 넓게 잡혀 있으면 쓰인 데까지만.
        func clamp(_ a: SheetPrintSetup.Area) -> SheetPrintSetup.Area? {
            let r = min(a.rows.upperBound, y.count - 1), c = min(a.cols.upperBound, x.count - 1)
            return r >= a.rows.lowerBound && c >= a.cols.lowerBound ? .init(rows: a.rows.lowerBound...r, cols: a.cols.lowerBound...c) : nil
        }
        private func rect(_ rows: ClosedRange<Int>, _ cols: ClosedRange<Int>) -> CGRect {
            CGRect(x: x[cols.lowerBound - 1], y: y[rows.lowerBound - 1], width: x[cols.upperBound] - x[cols.lowerBound - 1], height: y[rows.upperBound] - y[rows.lowerBound - 1])
        }
        private func tile(_ r: CGRect, _ f: (OpaquePointer) -> Void) {
            guard r.width > 0, r.height > 0, let dl = as_tile(book.ptr, UInt32(sheet), Float(r.minX), Float(r.minY), Float(r.width), Float(r.height), 2) else { return }
            f(dl); as_drawlist_free(dl)
        }
        func blank(_ a: SheetPrintSetup.Area) -> Bool {
            let r = rect(a.rows, a.cols)
            if overlays.contains(where: { $0.frame.intersects(r) }) { return false }
            var empty = true
            tile(r) { dl in
                guard let p = as_drawlist_commands(dl) else { return }
                for c in UnsafeBufferPointer(start: p, count: Int(as_drawlist_count(dl))) {
                    if c.cmd_type == 3 && c.sub_type == 0 || c.cmd_type == 5 { continue }
                    if c.cmd_type == 0, c.color1.a == 0 || (c.color1.r == 255 && c.color1.g == 255 && c.color1.b == 255) { continue }
                    empty = false; break
                }
            }
            return empty
        }
        func draw(_ c: CGContext, _ p: SheetPaging.Page, setup: SheetPrintSetup, margins: (Double, Double), inner: (Double, Double), grid: Bool) {
            let k = CGFloat(p.scale), body = rect(p.area.rows, p.area.cols)
            let th = p.titleRows.map { rect($0, p.area.cols).height } ?? 0, tw = p.titleCols.map { rect(p.area.rows, $0).width } ?? 0
            var ox = CGFloat(margins.0), oy = CGFloat(margins.1)
            if setup.centerH { ox += max(0, (CGFloat(inner.0) - (body.width + tw) * k) / 2) }
            if setup.centerV { oy += max(0, (CGFloat(inner.1) - (body.height + th) * k) / 2) }
            func block(_ rows: ClosedRange<Int>, _ cols: ClosedRange<Int>, _ dx: CGFloat, _ dy: CGFloat) {
                let r = rect(rows, cols)
                guard r.width > 0, r.height > 0 else { return }
                c.saveGState()
                c.translateBy(x: ox + dx * k, y: oy + dy * k); c.scaleBy(x: k, y: k); c.translateBy(x: -r.minX, y: -r.minY)
                c.clip(to: r.insetBy(dx: -0.75, dy: -0.75))      // 가장자리 테두리가 반만 나오지 않게
                tile(r) { SheetPainter.drawCommands(c, $0, pal, grid: grid, marks: false) }
                for o in overlays where o.frame.intersects(r) { overlay(c, o.info, o.index, o.frame) }
                c.restoreGState()
            }
            block(p.area.rows, p.area.cols, tw, th)
            if let t = p.titleRows { block(t, p.area.cols, tw, 0) }
            if let t = p.titleCols { block(p.area.rows, t, 0, th) }
            if let a = p.titleRows, let b = p.titleCols { block(a, b, 0, 0) }
        }
        private func overlay(_ c: CGContext, _ o: ASOverlayInfo, _ i: UInt32, _ f: CGRect) {
            c.saveGState(); defer { c.restoreGState() }
            c.translateBy(x: f.midX, y: f.midY); c.rotate(by: CGFloat(o.rotation_deg) * .pi / 180)
            // 차트·도형은 선으로, 그림은 화소로.
            if o.kind == 0 || o.kind == 3, let dl = as_sheet_overlay_drawlist(book.ptr, UInt32(sheet), i) {
                c.translateBy(x: -f.width / 2, y: -f.height / 2)
                SheetPainter.drawCommands(c, dl, pal.forChartOverlay()); as_drawlist_free(dl)
                return
            }
            if images[i] == nil { images[i] = SheetPainter.drawOverlay(book: book, sheet: UInt32(sheet), index: i, info: o, screenSize: f.size, screenScale: 4, palette: pal.forChartOverlay()) }
            guard let m = images[i] else { return }
            c.scaleBy(x: 1, y: -1); c.interpolationQuality = .high
            c.draw(m, in: CGRect(x: -f.width / 2, y: -f.height / 2, width: f.width, height: f.height))
        }
    }
}
