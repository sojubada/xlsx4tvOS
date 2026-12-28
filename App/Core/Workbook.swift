import Foundation

/// 셀 주소·수식 글 다루기.
enum CellRef {
    static let maxRow = 1_048_576, maxCol = 16_384
    static func letters(_ col: Int) -> String {
        var c = col, s = ""
        while c > 0 { s = String(UnicodeScalar(UInt8(65 + (c - 1) % 26))) + s; c = (c - 1) / 26 }
        return s
    }
    static func name(_ row: Int, _ col: Int) -> String { letters(col) + String(row) }
    static func parse(_ s: String) -> (row: Int, col: Int)? {
        var col = 0, row = 0, digits = 0, alpha = 0
        for u in s.uppercased().unicodeScalars where u != "$" {
            if ("A"..."Z").contains(u), digits == 0 { col = col * 26 + Int(u.value) - 64; alpha += 1 }
            else if ("0"..."9").contains(u), alpha > 0 { row = row * 10 + Int(u.value) - 48; digits += 1 }
            else { return nil }
            if alpha > 3 || digits > 7 { return nil }
        }
        guard alpha > 0, digits > 0, (1...maxRow).contains(row), (1...maxCol).contains(col) else { return nil }
        return (row, col)
    }

    /// 수식 안의 상대 참조를 옮긴다(복사·붙이기, 공유 수식). 글자열과 시트 이름 안은 건드리지 않는다.
    static func shift(_ f: String, dr: Int, dc: Int) -> String {
        if dr == 0 && dc == 0 { return f }
        let s = Array(f.unicodeScalars)
        var out = String.UnicodeScalarView()
        func word(_ u: UnicodeScalar) -> Bool { u == "_" || u == "." || u == "\\" || CharacterSet.alphanumerics.contains(u) }
        var i = 0
        while i < s.count {
            if s[i] == "\"" || s[i] == "'" {
                let q = s[i]
                out.append(q); i += 1
                while i < s.count { out.append(s[i]); i += 1; if s[i - 1] == q { break } }
                continue
            }
            let startOK = i == 0 || !(word(s[i - 1]) || s[i - 1] == "$")
            if startOK, s[i] == "$" || ("A"..."Z").contains(s[i]) || ("a"..."z").contains(s[i]) {
                var j = i
                let absC = s[j] == "$"; if absC { j += 1 }
                let c0 = j
                while j < s.count, j - c0 < 4, ("A"..."Z").contains(s[j]) || ("a"..."z").contains(s[j]) { j += 1 }
                let c1 = j
                let absR = j < s.count && s[j] == "$"; if absR { j += 1 }
                let r0 = j
                while j < s.count, ("0"..."9").contains(s[j]) { j += 1 }
                let tail = j < s.count ? s[j] : " "
                if c1 > c0, j > r0, !word(tail), tail != "(", tail != "!",
                   let p = parse(String(String.UnicodeScalarView(s[c0..<c1])) + String(String.UnicodeScalarView(s[r0..<j]))) {
                    let r = absR ? p.row : p.row + dr, c = absC ? p.col : p.col + dc
                    if (1...maxRow).contains(r), (1...maxCol).contains(c) {
                        out.append(contentsOf: ((absC ? "$" : "") + letters(c) + (absR ? "$" : "") + String(r)).unicodeScalars)
                    } else { out.append(contentsOf: "#REF!".unicodeScalars) }
                    i = j; continue
                }
                // 참조가 아니면 낱말을 통째로 넘긴다(LOG10 의 G10 을 참조로 보지 않게).
                while i < s.count, word(s[i]) || s[i] == "$" { out.append(s[i]); i += 1 }
                continue
            }
            if word(s[i]) { while i < s.count, word(s[i]) { out.append(s[i]); i += 1 }; continue }
            out.append(s[i]); i += 1
        }
        return String(out)
    }
}

struct CellPatch: Hashable {
    enum Fmt: Hashable { case general, comma, percent, won, date, moreDecimals, lessDecimals, code(String) }
    /// 테두리: 어느 변에(고른 범위 안에서의 자리로 푼 것), 무슨 선.
    struct Edge: Hashable { var sides: Set<String>; var style: String?; var color: UInt32 = 0 }
    var bold: Bool?, italic: Bool?, underline: Bool?
    var color: UInt32??, fill: UInt32??
    var align: String?
    var size: Double?
    var format: Fmt?
    var border: Bool?
    var font: String?, strike: Bool?
    var vertical: String?, wrap: Bool?, indentBy: Int?, rotation: Int?
    var edges: Edge?
    /// 모든 서식을 처음으로.
    var clear = false
}

/// 엔진이 계산해 준 수식 값.
enum CalcValue { case number(Double), text(String), bool(Bool), error(String) }

/// 통합 문서(xlsx) 편집. 읽기·계산·그리기는 argosheet 엔진이 하고, 여기서는 파일 안의 XML 을 고친다.
final class Workbook {
    struct Sheet: Equatable { let name: String; let part: String; let hidden: Bool }
    private(set) var package: OfficePackage
    let mainPart: String
    private(set) var sheets: [Sheet]
    let date1904: Bool

    private struct Loaded { var doc: XDocument; var data: XNode; var rows: [Int: XNode] }
    private var loaded: [Int: Loaded] = [:]
    private var touched = Set<Int>()
    private var strings: [String]?
    private var styles: XDocument?
    private var stylesPart: String?
    private var stylesTouched = false
    private var made: [String: Int] = [:]

    private struct Change { let sheet: Int; let row: Int; let col: Int; let before: XNode?; let after: XNode? }
    /// 문서 통째의 앞뒤(행 넣기, 시트 추가처럼 여러 부분을 함께 바꾸는 일).
    private struct Whole { let package: OfficePackage; let sheets: [Sheet] }
    private struct Step { var cells: [Change]; var cols: (Int, XNode?, XNode?)?; var memos: (Int, [CellMemo], [CellMemo])? = nil; var whole: (Whole, Whole)? = nil; let cursor: (Int, Int, Int) }
    private var memoCache: [Int: [CellMemo]] = [:]
    private var memoTouched = Set<Int>()
    private var undoStack: [Step] = [], redoStack: [Step] = []
    private var current: [Change] = []
    private(set) var revision = 0
    private var counter = 0
    private var history: [Int] = [], future: [Int] = []
    private(set) var savedRevision = 0

    init(data: Data) throws {
        package = try OfficePackage(data: data)
        guard let m = package.mainPart() else { throw ZipError("통합 문서 부분을 찾지 못했습니다") }
        mainPart = m
        let wb = try package.xml(m)
        guard wb.root.local == "workbook", wb.root.child("sheets") != nil else { throw ZipError("엑셀 문서(xlsx)가 아닙니다") }
        sheets = Self.list(package, m)
        date1904 = ["1", "true"].contains(wb.root.child("workbookPr")?.attr("date1904") ?? "")
        stylesPart = package.related(m, "styles")
    }

    private static func list(_ p: OfficePackage, _ m: String) -> [Sheet] {
        let rels = p.rels(m)
        return ((try? p.xml(m))?.root.child("sheets")?.all("sheet") ?? []).map { s in
            Sheet(name: s.attr("name") ?? "?", part: s.prefixedAttr("id").flatMap { rels[$0]?.target } ?? "", hidden: (s.attr("state") ?? "visible") != "visible")
        }
    }

    /// 지금까지 고친 것을 모두 담은 꾸러미를 만들어 바꾸고, 다시 읽는다. 되돌리면 통째로 되돌아간다.
    func restructure(_ cursor: (Int, Int, Int), _ f: (inout OfficePackage) throws -> Void) throws {
        let base = try flushed()
        var next = base
        try f(&next)
        try recalcOnLoad(&next)
        let before = Whole(package: base, sheets: sheets), after = Whole(package: next, sheets: Self.list(next, mainPart))
        guard after.sheets.contains(where: { !$0.hidden }) else { throw ZipError("보이는 시트가 하나는 있어야 합니다") }
        load(after)
        push(Step(cells: [], cols: nil, whole: (before, after), cursor: cursor))
    }
    private func load(_ w: Whole) {
        package = w.package; sheets = w.sheets
        loaded = [:]; touched = []; strings = nil; styles = nil; stylesTouched = false; made = [:]; memoCache = [:]; memoTouched = []
        stylesPart = package.related(mainPart, "styles")
    }
    private func push(_ st: Step) {
        undoStack.append(st); if undoStack.count > 200 { undoStack.removeFirst(); if !history.isEmpty { history.removeFirst() } }
        redoStack = []; future = []; history.append(revision); counter += 1; revision = counter
    }

    var isDirty: Bool { revision != savedRevision }
    func markSaved() { savedRevision = revision }
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    // MARK: 시트 읽기

    private func sheet(_ i: Int) throws -> Loaded {
        if let l = loaded[i] { return l }
        guard sheets.indices.contains(i), !sheets[i].part.isEmpty else { throw ZipError("시트를 찾지 못했습니다") }
        var doc = try package.xml(sheets[i].part)
        doc.root = doc.root.copy()
        guard let di = doc.root.children.firstIndex(where: { $0.local == "sheetData" }) else { throw ZipError("셀이 없는 시트(차트 시트)는 고칠 수 없습니다") }
        let data = doc.root.children[di].copy()
        doc.root.children[di] = data
        var rows: [Int: XNode] = [:]
        var prevRow = 0
        // 행·칸 번호를 생략한 파일도 있다. 고치기 쉽게 모두 적어 둔다.
        for r in data.children where r.local == "row" {
            let n = r.attr("r").flatMap(Int.init) ?? prevRow + 1
            r.set("r", String(n)); prevRow = n
            var prevCol = 0
            for c in r.children where c.local == "c" {
                let col = c.attr("r").flatMap(CellRef.parse)?.col ?? prevCol + 1
                c.set("r", CellRef.name(n, col)); prevCol = col
            }
            rows[n] = r
        }
        let l = Loaded(doc: doc, data: data, rows: rows)
        loaded[i] = l
        return l
    }

    /// 시트 XML 의 뿌리(인쇄 설정을 읽는 데 쓴다).
    func sheetRoot(_ i: Int) -> XNode? { (try? sheet(i))?.doc.root }

    private func node(_ s: Int, _ row: Int, _ col: Int) throws -> XNode? {
        let name = CellRef.name(row, col)
        return try sheet(s).rows[row]?.children.first { $0.local == "c" && $0.attr("r") == name }
    }

    private func shared(_ i: Int) -> String {
        if strings == nil {
            strings = package.related(mainPart, "sharedStrings").flatMap { package.xmlIfPresent($0) }?.root.all("si").map(Self.plain) ?? []
        }
        return strings!.indices.contains(i) ? strings![i] : ""
    }
    private static func plain(_ si: XNode) -> String {
        si.children.map { $0.local == "t" ? $0.allText : $0.local == "r" ? ($0.child("t")?.allText ?? "") : "" }.joined()
    }

    /// 입력줄에 보일 원래 내용. 수식은 = 로 시작한다.
    func editText(_ s: Int, _ row: Int, _ col: Int) throws -> String {
        guard let c = try node(s, row, col) else { return "" }
        if let f = c.child("f") {
            var t = f.allText
            if t.isEmpty, f.attr("t") == "shared", let si = f.attr("si") {
                outer: for r in try sheet(s).data.children {
                    for m in r.children where m.local == "c" {
                        if let g = m.child("f"), g.attr("si") == si, !g.allText.isEmpty, let p = m.attr("r").flatMap(CellRef.parse) {
                            t = CellRef.shift(g.allText, dr: row - p.row, dc: col - p.col); break outer
                        }
                    }
                }
            }
            return "=" + t
        }
        let v = c.child("v")?.allText ?? ""
        switch c.attr("t") ?? "n" {
        case "s": return shared(Int(v) ?? -1)
        case "inlineStr": return c.child("is").map(Self.plain) ?? ""
        case "b": return v == "1" ? "TRUE" : "FALSE"
        case "str", "e", "d": return v
        default:
            guard let d = Double(v) else { return v }
            let code = formatCode(Int(c.attr("s") ?? "0") ?? 0)
            if Self.isDate(code), d >= 0, d < 2_958_466 { return Self.dateText(d, date1904: date1904) }
            if code.contains("%") { return Self.trim(d * 100) + "%" }
            return Self.trim(d)
        }
    }
    static func trim(_ d: Double) -> String {
        if d == d.rounded(), abs(d) < 1e15 { return String(Int64(d)) }
        let s = String(format: "%.15g", d)
        return s
    }
    static func isDate(_ code: String) -> Bool {
        var s = "", quoted = false, bracket = false
        for c in code.lowercased() {
            if c == "\"" { quoted.toggle(); continue }
            if c == "[" { bracket = true }
            if !quoted, !bracket { s.append(c) }
            if c == "]" { bracket = false }
        }
        return (s.contains("y") || s.contains("d")) && !s.contains("general")
    }
    private static var utc: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    static func dateText(_ v: Double, date1904: Bool) -> String {
        var n = v + (date1904 ? 1462 : 0)
        if n < 60 { n += 1 }                                  // 엑셀은 1900-02-29 가 있다고 센다
        let sec = (n - 25569) * 86400
        let d = utc.dateComponents([.year, .month, .day, .hour, .minute], from: Date(timeIntervalSince1970: sec.rounded()))
        let day = String(format: "%04d-%02d-%02d", d.year ?? 0, d.month ?? 0, d.day ?? 0)
        return (d.hour ?? 0) == 0 && (d.minute ?? 0) == 0 ? day : day + String(format: " %02d:%02d", d.hour ?? 0, d.minute ?? 0)
    }
    static func serial(_ y: Int, _ m: Int, _ d: Int, date1904: Bool) -> Double? {
        guard (1900...9999).contains(y), (1...12).contains(m), (1...31).contains(d),
              let date = utc.date(from: DateComponents(year: y, month: m, day: d)), utc.component(.day, from: date) == d else { return nil }
        var n = (date.timeIntervalSince1970 / 86400).rounded() + 25569
        if n <= 60 { n -= 1 }
        return n - (date1904 ? 1462 : 0)
    }

    // MARK: 넣기

    enum Input: Equatable { case empty, formula(String), number(Double, CellPatch.Fmt?), bool(Bool), text(String) }

    static func interpret(_ raw: String, date1904: Bool = false) -> Input {
        if raw.isEmpty { return .empty }
        if raw.hasPrefix("'") { return .text(String(raw.dropFirst())) }
        if raw.hasPrefix("="), raw.count > 1 { return .formula(String(raw.dropFirst())) }
        let t = raw.trimmingCharacters(in: .whitespaces)
        if t.uppercased() == "TRUE" { return .bool(true) }
        if t.uppercased() == "FALSE" { return .bool(false) }
        func num(_ s: String) -> Double? {
            guard !s.isEmpty, s.unicodeScalars.allSatisfy({ "0123456789.+-eE".unicodeScalars.contains($0) }), let v = Double(s), v.isFinite else { return nil }
            return v
        }
        if let v = num(t) { return .number(v, nil) }
        if t.hasSuffix("%"), let v = num(String(t.dropLast())) { return .number(v / 100, .percent) }
        var body = t, fmt = CellPatch.Fmt.comma
        for p in ["₩", "\\"] where body.hasPrefix(p) { body.removeFirst(); fmt = .won }
        if body.range(of: "^[+-]?[0-9]{1,3}(,[0-9]{3})+(\\.[0-9]+)?$", options: .regularExpression) != nil || (fmt == .won && num(body) != nil),
           let v = num(body.replacingOccurrences(of: ",", with: "")) { return .number(v, fmt) }
        let parts = t.split(whereSeparator: { "-/.".contains($0) }).map(String.init)
        if parts.count == 3, parts[0].count == 4, t.range(of: "^[0-9]{4}([-/.])[0-9]{1,2}\\1[0-9]{1,2}\\.?$", options: .regularExpression) != nil,
           let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]), let v = serial(y, m, d, date1904: date1904) { return .number(v, .date) }
        return .text(raw)
    }

    private func place(_ s: Int, _ row: Int, _ col: Int, _ new: XNode?) throws {
        var l = try sheet(s)
        let name = CellRef.name(row, col)
        if let r = l.rows[row] {
            if let i = r.children.firstIndex(where: { $0.local == "c" && $0.attr("r") == name }) {
                if let new { r.children[i] = new } else { r.children.remove(at: i) }
            } else if let new {
                let i = r.children.firstIndex { $0.local == "c" && ($0.attr("r").flatMap(CellRef.parse)?.col ?? 0) > col }
                    ?? r.children.firstIndex { $0.local != "c" && $0.kind == .element } ?? r.children.count
                r.children.insert(new, at: i)
            }
            r.set("spans", nil)
        } else if let new {
            let r = XNode(l.data.prefix + "row", [("r", String(row))], [new])
            let i = l.data.children.firstIndex { ($0.attr("r").flatMap(Int.init) ?? 0) > row } ?? l.data.children.count
            l.data.children.insert(r, at: i)
            l.rows[row] = r
            loaded[s] = l
        }
        touched.insert(s)
    }

    private func change(_ s: Int, _ row: Int, _ col: Int, _ make: (XNode?) throws -> XNode?) throws {
        let old = try node(s, row, col)
        if let f = old?.child("f"), f.attr("t") == "array" || f.attr("t") == "dataTable" { throw ZipError("배열 수식 칸은 고칠 수 없습니다") }
        if let f = old?.child("f"), f.attr("t") == "shared", !f.allText.isEmpty { try unshare(s, f) }
        let before = try node(s, row, col)
        let after = try make(before)
        try place(s, row, col, after)
        current.append(Change(sheet: s, row: row, col: col, before: before, after: after))
    }

    /// 공유 수식의 원본 칸을 바꾸기 전에, 같이 쓰던 칸들에 저마다의 수식을 적어 준다.
    private func unshare(_ s: Int, _ master: XNode) throws {
        guard let si = master.attr("si") else { return }
        for r in try sheet(s).data.children {
            for c in r.children where c.local == "c" {
                guard let f = c.child("f"), f.attr("si") == si, let p = c.attr("r").flatMap(CellRef.parse) else { continue }
                let text = String(try editText(s, p.row, p.col).dropFirst())
                f.text = ""
                let g = XNode(f.name, [], [XNode(text: text)])
                pendingUnshare.append((c, g))
            }
        }
        for (c, g) in pendingUnshare { c.children = c.children.map { $0.local == "f" ? g : $0 } }
        pendingUnshare = []
    }
    private var pendingUnshare: [(XNode, XNode)] = []

    private func make(_ s: Int, _ row: Int, _ col: Int, _ input: Input, from old: XNode?) throws -> XNode? {
        let q = try sheet(s).data.prefix
        var style = old?.attr("s") ?? styleOfColumnOrRow(s, row, col)
        var kids: [XNode] = []
        var type: String?
        switch input {
        case .empty: break
        case .formula(let f): kids = [XNode(q + "f", [], [XNode(text: f)])]
        case .number(let v, let fmt):
            kids = [XNode(q + "v", [], [XNode(text: Self.trim(v) == String(v) ? String(v) : (v == v.rounded() && abs(v) < 1e15 ? Self.trim(v) : "\(v)"))])]
            // 서식이 없는 칸에 1,234 · 50% · 날짜를 치면 그 모양으로 보이게 한다.
            if let fmt, formatCode(Int(style ?? "0") ?? 0) == "General" { style = String(try restyle(Int(style ?? "0") ?? 0, CellPatch(format: fmt))) }
        case .bool(let b): type = "b"; kids = [XNode(q + "v", [], [XNode(text: b ? "1" : "0")])]
        case .text(let t):
            type = "inlineStr"
            kids = [XNode(q + "is", [], [XNode(q + "t", [("xml:space", "preserve")], [XNode(text: TextEditorModel.cleanMultiline(t))])])]
        }
        if kids.isEmpty && (style == nil || style == "0") { return nil }
        let n = XNode(q + "c", [("r", CellRef.name(row, col))], kids)
        n.set("s", style == "0" ? nil : style)
        n.set("t", type)
        return n
    }
    private func styleOfColumnOrRow(_ s: Int, _ row: Int, _ col: Int) -> String? {
        guard let l = try? sheet(s) else { return nil }
        if let r = l.rows[row], r.attr("customFormat") == "1", let v = r.attr("s") { return v }
        for c in l.doc.root.child("cols")?.all("col") ?? [] {
            if let a = c.attr("min").flatMap(Int.init), let b = c.attr("max").flatMap(Int.init), (a...max(a, b)).contains(col) { return c.attr("style") }
        }
        return nil
    }

    /// 여러 칸을 한 번에 바꾼다(되돌리기도 한 번).
    func set(_ s: Int, _ cells: [(row: Int, col: Int, text: String)], cursor: (Int, Int, Int)) throws {
        try paste(s, cells.map { Clip(row: $0.row, col: $0.col, text: $0.text, style: nil) }, cursor: cursor)
    }
    /// 한 칸의 내용과 서식 번호. style 이 nil 이면 있던 서식을 지킨다.
    struct Clip { var row: Int; var col: Int; var text: String; var style: String? }
    func style(_ s: Int, _ row: Int, _ col: Int) -> String { ((try? node(s, row, col)) ?? nil)?.attr("s") ?? "0" }
    func paste(_ s: Int, _ cells: [Clip], cursor: (Int, Int, Int)) throws {
        guard cells.count <= 50_000 else { throw ZipError("한 번에 5만 칸까지만 바꿀 수 있습니다(\(cells.count)칸)") }
        try step(cursor) {
            for c in cells {
                guard (1...CellRef.maxRow).contains(c.row), (1...CellRef.maxCol).contains(c.col) else { continue }
                // 붙여 넣는 칸은 서식이 따라오므로 글 그대로의 값만 읽고, 직접 친 칸은 모양까지 짐작한다.
                var input = Self.interpret(c.text, date1904: date1904)
                if c.style != nil, case .number(let v, _) = input { input = .number(v, nil) }
                try change(s, c.row, c.col) { old in
                    var from = old
                    if let st = c.style { let n = try old?.copy() ?? XNode(sheet(s).data.prefix + "c"); n.set("s", st); from = n }
                    return try make(s, c.row, c.col, input, from: from)
                }
            }
        }
    }
    func format(_ s: Int, rows: ClosedRange<Int>, cols: ClosedRange<Int>, _ p: CellPatch, cursor: (Int, Int, Int)) throws {
        guard rows.count * cols.count <= 20_000 else { throw ZipError("한 번에 2만 칸까지만 꾸밀 수 있습니다(\(rows.count * cols.count)칸)") }
        try step(cursor) {
            for r in rows { for c in cols {
                try change(s, r, c) { old in
                    let n = try old?.copy() ?? XNode(sheet(s).data.prefix + "c", [("r", CellRef.name(r, c))])
                    let base = Int(old?.attr("s") ?? styleOfColumnOrRow(s, r, c) ?? "0") ?? 0
                    n.set("s", String(try restyle(base, p)))
                    return n
                }
            } }
        }
    }
    /// 칸마다 다른 서식을 한 번에(범위의 바깥 테두리 등).
    func format(_ s: Int, _ cells: [(row: Int, col: Int, patch: CellPatch)], cursor: (Int, Int, Int)) throws {
        guard cells.count <= 20_000 else { throw ZipError("한 번에 2만 칸까지만 꾸밀 수 있습니다(\(cells.count)칸)") }
        try step(cursor) {
            for e in cells {
                try change(s, e.row, e.col) { old in
                    let n = try old?.copy() ?? XNode(sheet(s).data.prefix + "c", [("r", CellRef.name(e.row, e.col))])
                    n.set("s", String(try restyle(Int(old?.attr("s") ?? styleOfColumnOrRow(s, e.row, e.col) ?? "0") ?? 0, e.patch)))
                    return n
                }
            }
        }
    }
    /// 서식만 옮겨 바른다(서식 복사).
    func brush(_ s: Int, _ cells: [(row: Int, col: Int, style: String)], cursor: (Int, Int, Int)) throws {
        try step(cursor) {
            for e in cells {
                try change(s, e.row, e.col) { old in
                    let n = try old?.copy() ?? XNode(sheet(s).data.prefix + "c", [("r", CellRef.name(e.row, e.col))])
                    n.set("s", e.style == "0" ? nil : e.style)
                    return n.children.isEmpty && n.attr("s") == nil ? nil : n
                }
            }
        }
    }
    /// 칸을 통째로 바꿔 놓는다(정렬·중복 지우기). 수식은 옮긴 만큼 참조가 따라간다.
    func move(_ s: Int, _ cells: [(row: Int, col: Int, from: (row: Int, col: Int)?)], cursor: (Int, Int, Int)) throws {
        guard cells.count <= 100_000 else { throw ZipError("한 번에 10만 칸까지만 옮길 수 있습니다") }
        for e in cells { if let f = try node(s, e.row, e.col)?.child("f"), f.attr("t") == "array" { throw ZipError("배열 수식이 든 범위는 옮길 수 없습니다") } }
        // 읽기를 다 끝낸 뒤에 쓴다.
        let got: [(Int, Int, XNode?)] = try cells.map { e in
            guard let f = e.from, let old = try node(s, f.row, f.col) else { return (e.row, e.col, nil) }
            let n = old.copy(); n.set("r", CellRef.name(e.row, e.col))
            if old.child("f") != nil {
                let t = String(try editText(s, f.row, f.col).dropFirst())
                n.children = n.children.map { $0.local == "f" ? XNode($0.name, [], [XNode(text: CellRef.shift(t, dr: e.row - f.row, dc: e.col - f.col))]) : $0 }
            }
            return (e.row, e.col, n)
        }
        try step(cursor) { for (r, c, n) in got { try change(s, r, c) { _ in n } } }
    }
    private func step(_ cursor: (Int, Int, Int), _ f: () throws -> Void) throws {
        current = []
        do { try f() } catch {
            for c in current.reversed() { try? place(c.sheet, c.row, c.col, c.before) }
            current = []
            throw error
        }
        guard !current.isEmpty else { return }
        push(Step(cells: current, cols: nil, cursor: cursor))
        current = []
    }

    /// 되돌리고, 그때의 커서(시트, 행, 열)를 돌려준다.
    func undo() -> (Int, Int, Int)? {
        guard var st = undoStack.popLast() else { return nil }
        if let w = st.whole {
            // 그 뒤에 만든 서식까지 담아 두어야 다시 하기에서 서식 번호가 맞는다.
            st.whole = (w.0, (try? Whole(package: flushed(), sheets: sheets)) ?? w.1); load(w.0)
        }
        for c in st.cells.reversed() { try? place(c.sheet, c.row, c.col, c.before) }
        if let (s, before, _) = st.cols { putCols(s, before) }
        if let (s, before, _) = st.memos { memoCache[s] = before; memoTouched.insert(s) }
        redoStack.append(st); future.append(revision); revision = history.popLast() ?? 0
        return st.cursor
    }
    func redo() -> (Int, Int, Int)? {
        guard var st = redoStack.popLast() else { return nil }
        if let w = st.whole { st.whole = ((try? Whole(package: flushed(), sheets: sheets)) ?? w.0, w.1); load(w.1) }
        for c in st.cells { try? place(c.sheet, c.row, c.col, c.after) }
        if let (s, _, after) = st.cols { putCols(s, after) }
        if let (s, _, after) = st.memos { memoCache[s] = after; memoTouched.insert(s) }
        undoStack.append(st); history.append(revision); revision = future.popLast() ?? revision
        return st.cursor
    }

    // MARK: 메모(내용은 SheetMemos.swift)

    func memos(_ s: Int) -> [CellMemo] {
        if let l = memoCache[s] { return l }
        let l = readMemos(s); memoCache[s] = l; return l
    }
    func setMemos(_ s: Int, _ list: [CellMemo], at cursor: (Int, Int, Int)) {
        let l = list.sorted { ($0.row, $0.col) < ($1.row, $1.col) }
        push(Step(cells: [], cols: nil, memos: (s, memos(s), l), cursor: cursor))
        memoCache[s] = l; memoTouched.insert(s)
    }

    /// 통째로 바꾼 일에 이어 메모 자리를 맞춘다. 되돌리기 한 번에 함께 되돌아간다.
    func replaceMemos(_ s: Int, _ l: [CellMemo]) {
        memoCache[s] = l; memoTouched.insert(s)
        guard let st = undoStack.last, let w = st.whole, let p = try? flushed() else { return }
        undoStack[undoStack.count - 1].whole = (w.0, Whole(package: p, sheets: sheets))
    }

    // MARK: 열 너비

    private func putCols(_ s: Int, _ n: XNode?) {
        guard let l = try? sheet(s) else { return }
        var kids = l.doc.root.children.filter { $0.local != "cols" }
        if let n { kids.insert(n, at: kids.firstIndex { $0.local == "sheetData" } ?? kids.count) }
        l.doc.root.children = kids
        touched.insert(s)
    }
    /// 열 너비(글자 수 단위).
    func setWidth(_ s: Int, _ col: Int, _ chars: Double, cursor: (Int, Int, Int)) throws {
        let l = try sheet(s)
        let q = l.data.prefix
        let old = l.doc.root.child("cols")
        var out: [XNode] = []
        for c in old?.all("col") ?? [] {
            guard let a = c.attr("min").flatMap(Int.init), let b = c.attr("max").flatMap(Int.init) else { continue }
            guard (a...max(a, b)).contains(col) else { out.append(c); continue }
            if a < col { let x = c.copy(); x.set("max", String(col - 1)); out.append(x) }
            let x = c.copy(); x.set("min", String(col)); x.set("max", String(col)); out.append(x)
            if b > col { let y = c.copy(); y.set("min", String(col + 1)); out.append(y) }
        }
        let mine: XNode
        if let i = out.firstIndex(where: { $0.attr("min") == String(col) && $0.attr("max") == String(col) }) { mine = out[i].copy(); out[i] = mine }
        else { mine = XNode(q + "col", [("min", String(col)), ("max", String(col))]); out.append(mine) }
        mine.set("width", String(format: "%.2f", min(255, max(1, chars)))); mine.set("customWidth", "1"); mine.set("hidden", nil)
        out.sort { (Int($0.attr("min") ?? "") ?? 0) < (Int($1.attr("min") ?? "") ?? 0) }
        let new = XNode(q + "cols", [], out)
        putCols(s, new)
        push(Step(cells: [], cols: (s, old, new), cursor: cursor))
    }

    // MARK: 서식

    private func loadStyles() throws -> XDocument {
        if let s = styles { return s }
        guard let p = stylesPart else { throw ZipError("서식 부분이 없는 문서입니다") }
        styles = try package.xml(p)
        styles!.root = styles!.root.copy()
        return styles!
    }
    private func xf(_ i: Int) -> XNode? {
        let l = (try? loadStyles())?.root.child("cellXfs")?.all("xf") ?? []
        return l.indices.contains(i) ? l[i] : nil
    }
    func formatCode(_ style: Int) -> String {
        guard let id = xf(style)?.attr("numFmtId").flatMap(Int.init), id != 0 else { return "General" }
        if let c = styles?.root.child("numFmts")?.all("numFmt").first(where: { $0.attr("numFmtId") == String(id) })?.attr("formatCode") { return c }
        return [1: "0", 2: "0.00", 3: "#,##0", 4: "#,##0.00", 9: "0%", 10: "0.00%", 14: "yyyy-mm-dd", 22: "yyyy-mm-dd h:mm", 49: "@"][id]
            ?? ((15...17).contains(id) || (27...36).contains(id) || (50...58).contains(id) ? "yyyy-mm-dd" : "#")
    }
    /// 지금 서식(도구 막대 켜짐 표시용).
    struct Look { var bold = false, italic = false, underline = false, strike = false, wrap = false; var align = "", vertical = "", font = "", size = 11.0; var rotation = 0 }
    func look(_ s: Int, _ row: Int, _ col: Int) -> Look {
        var l = Look()
        let fonts = (try? loadStyles())?.root.child("fonts")?.all("font") ?? []
        let id = (try? node(s, row, col)).flatMap { $0 }?.attr("s") ?? styleOfColumnOrRow(s, row, col)
        let x = id.flatMap(Int.init).flatMap(xf) ?? xf(0)
        let k = x?.attr("fontId").flatMap(Int.init) ?? 0, f = fonts.indices.contains(k) ? fonts[k] : nil
        l.bold = Num.on(f?.child("b")) ?? false; l.italic = Num.on(f?.child("i")) ?? false; l.underline = f?.child("u") != nil; l.strike = Num.on(f?.child("strike")) ?? false
        l.font = f?.child("name")?.attr("val") ?? ""; l.size = f?.child("sz")?.attr("val").flatMap(Double.init) ?? 11
        let a = x?.child("alignment")
        l.align = a?.attr("horizontal") ?? ""; l.vertical = a?.attr("vertical") ?? ""; l.wrap = ["1", "true"].contains(a?.attr("wrapText") ?? ""); l.rotation = a?.attr("textRotation").flatMap(Int.init) ?? 0
        return l
    }

    private func restyle(_ base: Int, _ p: CellPatch) throws -> Int {
        let key = "\(base)|\(p)"
        if let v = made[key] { return v }
        let doc = try loadStyles()
        let root = doc.root, q = root.prefix
        guard let xfs = root.child("cellXfs") else { throw ZipError("서식 표가 없습니다") }
        let x = (xf(p.clear ? 0 : base) ?? XNode(q + "xf", [("numFmtId", "0"), ("fontId", "0"), ("fillId", "0"), ("borderId", "0"), ("xfId", "0")])).copy()
        func append(_ list: String, _ n: XNode) -> Int {
            guard let i = root.children.firstIndex(where: { $0.local == list }) else { return 0 }
            let l = root.children[i].with(children: root.children[i].elements + [n])
            l.set("count", String(l.children.count))
            root.children[i] = l
            return l.children.count - 1
        }
        if p.bold != nil || p.italic != nil || p.underline != nil || p.color != nil || p.size != nil || p.font != nil || p.strike != nil {
            let fonts = root.child("fonts")?.all("font") ?? []
            let i = x.attr("fontId").flatMap(Int.init) ?? 0
            let f = fonts.indices.contains(i) ? fonts[i].copy() : XNode(q + "font", [], [XNode(q + "sz", [("val", "11")])])
            func flag(_ n: String, _ v: Bool?) {
                guard let v else { return }
                f.children.removeAll { $0.local == n }
                if v { f.children.insert(XNode(q + n), at: 0) }
            }
            flag("strike", p.strike); flag("u", p.underline); flag("i", p.italic); flag("b", p.bold)
            if let n = p.font {
                f.children.removeAll { ["name", "family", "charset", "scheme"].contains($0.local) }
                f.children.append(XNode(q + "name", [("val", n)]))
            }
            if let c = p.color {
                f.children.removeAll { $0.local == "color" }
                if let c { f.children.insert(XNode(q + "color", [("rgb", "FF" + Num.hex(c))]), at: f.children.firstIndex { ["name", "family", "charset", "scheme"].contains($0.local) } ?? f.children.count) }
            }
            if let s = p.size, let k = f.children.firstIndex(where: { $0.local == "sz" }) { f.children[k] = XNode(q + "sz", [("val", Self.trim(s))]) }
            x.set("fontId", String(append("fonts", f))); x.set("applyFont", "1")
        }
        if let c = p.fill {
            let id: Int
            if let c {
                id = append("fills", XNode(q + "fill", [], [XNode(q + "patternFill", [("patternType", "solid")], [
                    XNode(q + "fgColor", [("rgb", "FF" + Num.hex(c))]), XNode(q + "bgColor", [("indexed", "64")])])]))
            } else { id = 0 }
            x.set("fillId", String(id)); x.set("applyFill", "1")
        }
        if let b = p.border {
            let id: Int
            if b {
                let side = { (n: String) in XNode(q + n, [("style", "thin")], [XNode(q + "color", [("auto", "1")])]) }
                id = append("borders", XNode(q + "border", [], [side("left"), side("right"), side("top"), side("bottom"), XNode(q + "diagonal")]))
            } else { id = 0 }
            x.set("borderId", String(id)); x.set("applyBorder", "1")
        }
        if let e = p.edges {
            let all = root.child("borders")?.all("border") ?? [], i = x.attr("borderId").flatMap(Int.init) ?? 0
            let b = all.indices.contains(i) ? all[i] : XNode(q + "border")
            let kids = ["left", "right", "top", "bottom", "diagonal"].map { n -> XNode in
                guard e.sides.contains(n) else { return b.child(n) ?? XNode(q + n) }
                guard let st = e.style else { return XNode(q + n) }
                return XNode(q + n, [("style", st)], [XNode(q + "color", [("rgb", "FF" + Num.hex(e.color))])])
            }
            x.set("borderId", String(append("borders", XNode(q + "border", b.attrs.map { ($0.name, $0.value) }, kids)))); x.set("applyBorder", "1")
        }
        if p.align != nil || p.vertical != nil || p.wrap != nil || p.indentBy != nil || p.rotation != nil {
            let old = x.child("alignment")?.copy() ?? XNode(q + "alignment")
            if let a = p.align { old.set("horizontal", a.isEmpty ? nil : a); if !["left", "right", "distributed"].contains(a) { old.set("indent", nil) } }
            if let v = p.vertical { old.set("vertical", v.isEmpty ? nil : v) }
            if let w = p.wrap { old.set("wrapText", w ? "1" : nil) }
            if let r = p.rotation { old.set("textRotation", r == 0 ? nil : String(r)) }
            if let d = p.indentBy {
                let n = max(0, min(15, (old.attr("indent").flatMap(Int.init) ?? 0) + d))
                old.set("indent", n == 0 ? nil : String(n))
                if n > 0, !["left", "right", "distributed"].contains(old.attr("horizontal") ?? "") { old.set("horizontal", "left") }
            }
            x.children.removeAll { $0.local == "alignment" }
            x.children.insert(old, at: 0); x.set("applyAlignment", "1")
        }
        if let f = p.format {
            let cur = formatCode(base)
            var id: Int?, code: String?
            switch f {
            case .general: id = 0
            case .comma: id = 3
            case .percent: id = 9
            case .won: code = "\"₩\"#,##0"
            case .date: code = "yyyy-mm-dd"
            case .code(let c): code = c
            case .moreDecimals, .lessDecimals:
                var c = cur == "General" ? "0" : cur.components(separatedBy: ";")[0]
                if let r = c.range(of: "\\.0+", options: .regularExpression) {
                    if f == .moreDecimals { c.insert("0", at: r.upperBound) }
                    else if c[r].count <= 2 { c.removeSubrange(r) } else { c.remove(at: c.index(before: r.upperBound)) }
                } else if f == .moreDecimals, let z = c.range(of: "0", options: .backwards) { c.replaceSubrange(z, with: "0.0") }
                code = c
            }
            if let code {
                let known = root.child("numFmts")?.all("numFmt") ?? []
                if let k = known.first(where: { $0.attr("formatCode") == code })?.attr("numFmtId").flatMap(Int.init) { id = k }
                else {
                    let n = max(163, known.compactMap { $0.attr("numFmtId").flatMap(Int.init) }.max() ?? 0) + 1
                    if root.child("numFmts") == nil { root.children.insert(XNode(q + "numFmts", [("count", "0")]), at: 0) }
                    _ = append("numFmts", XNode(q + "numFmt", [("numFmtId", String(n)), ("formatCode", code)]))
                    id = n
                }
            }
            x.set("numFmtId", String(id ?? 0)); x.set("applyNumberFormat", "1")
        }
        _ = xfs
        let idx = append("cellXfs", x)
        made[key] = idx
        stylesTouched = true
        return idx
    }

    // MARK: 저장

    /// 엔진이 다시 읽을 바이트. value 를 주면(저장할 때) 수식 칸에 계산값도 적는다 —
    /// 다시 계산하지 않는 프로그램(휴대폰 미리보기 등)에서도 새 값이 보이게.
    func serialized(value: ((Int, Int, Int) -> CalcValue?)? = nil, force: Bool = false) throws -> Data { try flushed(value: value, force: force).zip.serialized() }
    private func flushed(value: ((Int, Int, Int) -> CalcValue?)? = nil, force: Bool = false) throws -> OfficePackage {
        var out = package
        if value != nil, force || !touched.isEmpty {
            for i in sheets.indices where !sheets[i].part.isEmpty {
                guard loaded[i] != nil || ((try? package.zip.read(sheets[i].part)).map { $0.range(of: Data("<f".utf8)) != nil || $0.range(of: Data(":f>".utf8)) != nil } ?? false) else { continue }
                guard (try? sheet(i)) != nil else { continue }
                touched.insert(i)
            }
        }
        // 메모가 달라진 시트. 시트 본문에 그림 연결(legacyDrawing)이 새로 생길 수 있어 본문을 쓰기 전에 한다.
        var memoRoots: [Int: XNode] = [:]
        for i in memoTouched.sorted() {
            let root = try sheet(i).doc.root.copy()
            try writeMemos(memos(i), sheet: i, into: &out, sheetRoot: root)
            if root.children.count != (try sheet(i)).doc.root.children.count { memoRoots[i] = root }
        }
        for i in touched.union(memoRoots.keys).sorted() {
            var l = try sheet(i)
            if let r = memoRoots[i] { l.doc.root = r }
            if let value {
                for (r, row) in l.rows {
                    for c in row.children where c.local == "c" && c.child("f") != nil {
                        guard let col = c.attr("r").flatMap(CellRef.parse)?.col, let v = value(i, r, col) else { continue }
                        let (t, s): (String?, String)
                        switch v {
                        case .number(let d): (t, s) = (nil, d == d.rounded() && abs(d) < 1e15 ? Self.trim(d) : "\(d)")
                        case .text(let x): (t, s) = ("str", x)
                        case .bool(let b): (t, s) = ("b", b ? "1" : "0")
                        case .error(let e): (t, s) = ("e", e)
                        }
                        c.set("t", t)
                        c.children = c.children.filter { $0.local != "v" } + [XNode(c.prefix + "v", [], [XNode(text: s)])]
                    }
                }
            }
            // 넓어진 사용 범위를 적는다. 틀리면 어떤 프로그램은 새 칸을 읽지 않는다.
            if let d = l.doc.root.children.firstIndex(where: { $0.local == "dimension" }) {
                var r0 = Int.max, r1 = 0, c0 = Int.max, c1 = 0
                for (r, row) in l.rows { for c in row.children where c.local == "c" {
                    guard let p = c.attr("r").flatMap(CellRef.parse) else { continue }
                    r0 = min(r0, r); r1 = max(r1, r); c0 = min(c0, p.col); c1 = max(c1, p.col)
                } }
                let n = l.doc.root.children[d].copy()
                n.set("ref", r1 == 0 ? "A1" : CellRef.name(r0, c0) + (r0 == r1 && c0 == c1 ? "" : ":" + CellRef.name(r1, c1)))
                l.doc.root.children[d] = n
            }
            try out.zip.write(sheets[i].part, l.doc.data())
        }
        if stylesTouched, let s = styles, let p = stylesPart { try out.zip.write(p, s.data()) }
        if !touched.isEmpty { try recalcOnLoad(&out) }
        return out
    }

    private func recalcOnLoad(_ out: inout OfficePackage) throws {
        // 계산 순서표는 지우고, 엑셀이 열 때 다시 계산하게 한다.
        for (id, r) in out.rels(mainPart) where r.type == "calcChain" {
            out.zip.remove(r.target); try out.removeRel(mainPart, id: id); try out.setContentType(r.target, nil)
        }
        var wb = try out.xml(mainPart)
        let old = wb.root.child("calcPr")
        let pr = old?.copy() ?? XNode(wb.root.prefix + "calcPr")
        pr.set("fullCalcOnLoad", "1")
        if old != nil { wb.root = wb.root.with(children: wb.root.children.map { $0 === old ? pr : $0 }) }
        else {
            let after = ["oleSize", "customWorkbookViews", "pivotCaches", "smartTagPr", "smartTagTypes", "webPublishing", "fileRecoveryPr", "webPublishObjects", "extLst"]
            var kids = wb.root.children
            kids.insert(pr, at: kids.firstIndex { after.contains($0.local) } ?? kids.count)
            wb.root = wb.root.with(children: kids)
        }
        try out.zip.write(mainPart, wb.data())
    }

    /// 저장 검증: 시트마다 칸 수와 내용 지문.
    static func digest(_ data: Data) throws -> String {
        let w = try Workbook(data: data)
        var parts: [String] = ["시트 \(w.sheets.count)"]
        for i in w.sheets.indices {
            guard let l = try? w.sheet(i) else { parts.append("-"); continue }
            var n = 0
            var h: UInt64 = 1469598103934665603
            for r in l.data.children { for c in r.children where c.local == "c" {
                guard let p = c.attr("r").flatMap(CellRef.parse) else { continue }
                let t = (try? w.editText(i, p.row, p.col)) ?? ""
                if t.isEmpty { continue }
                n += 1
                for u in (CellRef.name(p.row, p.col) + "\u{1}" + t).utf8 { h = (h ^ UInt64(u)) &* 1099511628211 }
            } }
            parts.append("\(n):\(String(h, radix: 16))")
        }
        parts.append(MemoText.digest(w.sheets.indices.flatMap { s in w.memos(s).map { w.thread(s, $0) } }))
        return parts.joined(separator: " ")
    }
}
