import Foundation

/// 시트에 적힌 인쇄 설정(용지·방향·배율·인쇄 영역·제목 행·쪽 나누기).
struct SheetPrintSetup: Equatable {
    struct Area: Equatable { var rows: ClosedRange<Int>, cols: ClosedRange<Int> }
    var landscape: Bool?
    var paper: Int?
    var scale = 1.0
    /// 몇 쪽에 맞추나(0 = 상관없음). fit 이 꺼져 있으면 nil.
    var fitWide: Int?, fitTall: Int?
    var left = 50.4, right = 50.4, top = 54.0, bottom = 54.0        // 엑셀의 기본 여백(0.7·0.75인치)
    var rowBreaks: [Int] = [], colBreaks: [Int] = []               // 이 번호 뒤에서 나눈다
    var areas: [Area] = []
    var titleRows: ClosedRange<Int>?, titleCols: ClosedRange<Int>?
    var gridLines = false, centerH = false, centerV = false
    var header = "", footer = "", headerAt = 21.6, footerAt = 21.6   // 종이 끝에서의 거리

    /// 배율이나 쪽 맞춤을 사람이 정해 둔 시트인가.
    var hasScale: Bool { fitWide != nil || scale != 1 }

    static let papers: [Int: (Double, Double)] = [1: (612, 792), 3: (792, 1224), 5: (612, 1008), 8: (841.9, 1190.6), 9: (595.3, 841.9), 11: (419.5, 595.3), 12: (728.5, 1031.8), 13: (515.9, 728.5)]
    var paperSize: (Double, Double)? { paper.flatMap { Self.papers[$0] } }

    init() {}
    init(sheet r: XNode, names: [(name: String, text: String)]) {
        func on(_ v: String?) -> Bool { v == "1" || v == "true" }
        if let p = r.child("pageSetup") {
            landscape = p.attr("orientation").flatMap { $0 == "landscape" ? true : $0 == "portrait" ? false : nil }
            paper = p.attr("paperSize").flatMap(Int.init)
            if let s = p.attr("scale").flatMap(Double.init), (10...400).contains(s) { scale = s / 100 }
            if on(r.child("sheetPr")?.child("pageSetUpPr")?.attr("fitToPage")) {
                fitWide = min(999, max(0, p.attr("fitToWidth").flatMap(Int.init) ?? 1)); fitTall = min(999, max(0, p.attr("fitToHeight").flatMap(Int.init) ?? 1))
            }
        }
        if let m = r.child("pageMargins") {
            func v(_ k: String, _ d: Double) -> Double { m.attr(k).flatMap(Double.init).map { min(max(0, $0), 5) * 72 } ?? d }
            left = v("left", left); right = v("right", right); top = v("top", top); bottom = v("bottom", bottom)
            headerAt = v("header", headerAt); footerAt = v("footer", footerAt)
        }
        if let h = r.child("headerFooter") { header = h.child("oddHeader")?.allText ?? ""; footer = h.child("oddFooter")?.allText ?? "" }
        if let o = r.child("printOptions") { gridLines = on(o.attr("gridLines")); centerH = on(o.attr("horizontalCentered")); centerV = on(o.attr("verticalCentered")) }
        func breaks(_ n: String) -> [Int] { r.child(n)?.all("brk").compactMap { $0.attr("id").flatMap(Int.init) }.filter { $0 > 0 }.sorted() ?? [] }
        rowBreaks = breaks("rowBreaks"); colBreaks = breaks("colBreaks")
        for (n, t) in names {
            let parts = Self.areas(t)
            if n == "_xlnm.Print_Area" { areas = parts.compactMap { p in guard let a = p.rows, let b = p.cols else { return nil }; return Area(rows: a, cols: b) } }
            if n == "_xlnm.Print_Titles" { for p in parts { if p.cols == nil, let a = p.rows { titleRows = a }; if p.rows == nil, let b = p.cols { titleCols = b } } }
        }
    }
    /// "'시트 1'!$A$1:$D$20,시트!$1:$2" 를 푼다. 행만·열만인 것도 있다.
    static func areas(_ t: String) -> [(rows: ClosedRange<Int>?, cols: ClosedRange<Int>?)] {
        var out: [(rows: ClosedRange<Int>?, cols: ClosedRange<Int>?)] = [], cur = "", quoted = false, parts: [String] = []
        for c in t { if c == "'" { quoted.toggle() }; if c == ",", !quoted { parts.append(cur); cur = "" } else { cur.append(c) } }
        parts.append(cur)
        for p in parts {
            guard let ref = p.split(separator: "!").last else { continue }
            let e = ref.replacingOccurrences(of: "$", with: "").split(separator: ":").map(String.init)
            guard let a = e.first else { continue }
            let b = e.count > 1 ? e[1] : a
            func col(_ s: String) -> Int? { s.allSatisfy { $0.isLetter } ? CellRef.parse(s + "1")?.col : nil }
            if let x = CellRef.parse(a), let y = CellRef.parse(b) { out.append((min(x.row, y.row)...max(x.row, y.row), min(x.col, y.col)...max(x.col, y.col))) }
            else if let x = Int(a), let y = Int(b), x > 0, y > 0 { out.append((min(x, y)...max(x, y), nil)) }
            else if let x = col(a), let y = col(b) { out.append((nil, min(x, y)...max(x, y))) }
        }
        return out
    }
}

/// 시트를 쪽으로 나눈다. 크기는 모두 시트의 pt.
struct SheetPaging {
    enum Mode { case width, file, whole }
    struct Page: Equatable { let area: SheetPrintSetup.Area; let titleRows: ClosedRange<Int>?; let titleCols: ClosedRange<Int>?; let scale: Double }

    /// 줄(행 또는 열)을 limit 안에 드는 만큼씩 끊는다. 한 줄이 limit 보다 크면 그 줄만 한 쪽.
    static func split(_ r: ClosedRange<Int>, _ size: (Int) -> Double, limit: Double, breaks: [Int]) -> [ClosedRange<Int>] {
        let cut = Set(breaks)
        var out: [ClosedRange<Int>] = [], from = r.lowerBound, sum = 0.0
        for i in r {
            let s = size(i)
            if i > from, sum + s > limit + 0.01 || cut.contains(i - 1) { out.append(from...(i - 1)); from = i; sum = 0 }
            sum += s
        }
        out.append(from...r.upperBound)
        return out
    }
    static func pages(_ area: SheetPrintSetup.Area, setup s: SheetPrintSetup, mode: Mode, width: Double, height: Double, colWidth: (Int) -> Double, rowHeight: (Int) -> Double) -> [Page] {
        let w = area.cols.reduce(0) { $0 + colWidth($1) }, h = area.rows.reduce(0) { $0 + rowHeight($1) }
        guard w > 0, h > 0, width > 1, height > 1 else { return [] }
        // 제목 행·열은 되풀이되므로 그 뒤 쪽에서는 자리를 차지한다.
        let tr = s.titleRows.map { $0.clamped(to: 1...max(1, area.rows.upperBound)) }, tc = s.titleCols.map { $0.clamped(to: 1...max(1, area.cols.upperBound)) }
        let th = tr?.reduce(0) { $0 + rowHeight($1) } ?? 0, tw = tc?.reduce(0) { $0 + colWidth($1) } ?? 0
        func lay(_ k: Double, colBreaks: [Int], rowBreaks: [Int]) -> [Page] {
            let cs = split(area.cols, colWidth, limit: max(1, width / k - tw), breaks: colBreaks), rs = split(area.rows, rowHeight, limit: max(1, height / k - th), breaks: rowBreaks)
            // 엑셀의 기본 순서: 아래로 먼저, 그다음 오른쪽.
            return cs.flatMap { c in rs.map { r in
                Page(area: .init(rows: r, cols: c), titleRows: tr.flatMap { $0.lowerBound < r.lowerBound ? $0.clamped(to: $0.lowerBound...max($0.lowerBound, r.lowerBound - 1)) : nil },
                     titleCols: tc.flatMap { $0.lowerBound < c.lowerBound ? $0.clamped(to: $0.lowerBound...max($0.lowerBound, c.lowerBound - 1)) : nil }, scale: k)
            } }
        }
        func floorScale(_ k: Double) -> Double { min(1, max(0.1, k)) }
        switch mode {
        case .width: return lay(floorScale(width / w), colBreaks: [], rowBreaks: s.rowBreaks)
        case .whole: return lay(min(1, max(0.05, min(width / w, height / h))) * 0.9999, colBreaks: [], rowBreaks: [])
        case .file:
            guard let fw = s.fitWide, let ft = s.fitTall else { return lay(s.scale, colBreaks: s.colBreaks, rowBreaks: s.rowBreaks) }
            // 쪽 수 안에 들 때까지 조금씩 줄인다.
            var k = 1.0
            while k > 0.1 {
                let p = lay(k, colBreaks: fw > 0 ? [] : s.colBreaks, rowBreaks: ft > 0 ? [] : s.rowBreaks)
                let nc = Set(p.map(\.area.cols)).count, nr = Set(p.map(\.area.rows)).count
                if fw == 0 || (nc <= fw && w * k <= width * Double(fw) + 0.5), ft == 0 || (nr <= ft && h * k <= height * Double(ft) + 0.5) { return p }
                k -= 0.01
            }
            return lay(0.1, colBreaks: [], rowBreaks: [])
        }
    }
}

extension Workbook {
    func printSetup(_ i: Int) -> SheetPrintSetup {
        guard let r = sheetRoot(i) else { return SheetPrintSetup() }
        let names = (try? package.xml(mainPart))?.root.child("definedNames")?.all("definedName").filter { $0.attr("localSheetId").flatMap(Int.init) == i }.compactMap { n in n.attr("name").map { ($0, n.allText) } } ?? []
        return SheetPrintSetup(sheet: r, names: names)
    }
}
