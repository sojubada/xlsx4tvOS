import Foundation

/// 시트 XML 의 자식 순서(순서가 틀리면 엑셀이 파일을 거절한다).
private let sheetOrder = ["sheetPr", "dimension", "sheetViews", "sheetFormatPr", "cols", "sheetData", "sheetCalcPr", "sheetProtection", "protectedRanges", "scenarios", "autoFilter", "sortState", "dataConsolidate",
                          "customSheetViews", "mergeCells", "phoneticPr", "conditionalFormatting", "dataValidations", "hyperlinks", "printOptions", "pageMargins", "pageSetup", "headerFooter", "rowBreaks", "colBreaks",
                          "customProperties", "cellWatches", "ignoredErrors", "smartTags", "drawing", "legacyDrawing", "legacyDrawingHF", "drawingHF", "picture", "oleObjects", "controls", "webPublishItems", "tableParts", "extLst"]
private let bookOrder = ["fileVersion", "fileSharing", "workbookPr", "workbookProtection", "bookViews", "sheets", "functionGroups", "externalReferences", "definedNames", "calcPr", "oleSize", "customWorkbookViews", "pivotCaches",
                         "smartTagPr", "smartTagTypes", "webPublishing", "fileRecoveryPr", "webPublishObjects", "extLst"]

extension XNode {
    /// 정해진 순서 자리에 자식을 넣거나 바꾼다. nil 이면 뺀다.
    func put(_ l: String, _ n: XNode?, order: [String]) {
        if let i = children.firstIndex(where: { $0.kind == .element && $0.local == l }) {
            if let n { children[i] = n } else { children.remove(at: i) }
            return
        }
        guard let n else { return }
        add(n, order: order)
    }
    func add(_ n: XNode, order: [String]) {
        let k = order.firstIndex(of: n.local) ?? order.count
        let i = children.lastIndex { $0.kind == .element && (order.firstIndex(of: $0.local) ?? order.count) <= k }.map { $0 + 1 } ?? 0
        children.insert(n, at: i)
    }
    /// 있으면 그것을, 없으면 만들어 넣고 준다.
    func ensure(_ l: String, order: [String]) -> XNode {
        if let c = child(l) { return c }
        let n = XNode(prefix + l); add(n, order: order); return n
    }
}

extension Workbook {
    typealias Cursor = (Int, Int, Int)
    typealias Area = SheetPrintSetup.Area

    /// 한 시트의 XML 을 고친다. 여기 오는 마디는 새로 읽은 것이라 바로 고쳐도 된다.
    func edit(_ s: Int, _ cursor: Cursor, _ f: (XNode, inout OfficePackage) throws -> Void) throws {
        let part = sheets[s].part
        try restructure(cursor) { p in
            var d = try p.xml(part)
            let before = p.zip.entries.first { $0.name == part }?.crc
            try f(d.root, &p)
            if p.zip.entries.first(where: { $0.name == part })?.crc != before { d = try p.xml(part) }
            try p.zip.write(part, d.data())
        }
    }
    private func editBook(_ cursor: Cursor, _ f: (XNode, inout OfficePackage) throws -> Void) throws {
        try restructure(cursor) { p in
            let d = try p.xml(mainPart)
            try f(d.root, &p)
            // 그 안에서 연결(rels)만 바뀌었으므로 본문은 한 번에 쓴다.
            try p.zip.write(mainPart, d.data())
        }
    }
    static func free(_ p: OfficePackage, _ stem: String, _ ext: String) -> String { var n = 1; while p.zip.contains("\(stem)\(n).\(ext)") { n += 1 }; return "\(stem)\(n).\(ext)" }
    var dir: String { let d = (mainPart as NSString).deletingLastPathComponent; return d.isEmpty ? "" : d + "/" }

    // MARK: 행·열 넣기/지우기

    /// 공유 수식을 저마다의 수식으로 푼다(행·열이 움직이면 기준이 어긋난다).
    private static func unshareAll(_ data: XNode) {
        var base: [String: (String, Int, Int)] = [:]
        for r in data.children { for c in r.children { if let f = c.child("f"), f.attr("t") == "shared", let si = f.attr("si"), !f.allText.isEmpty, let p = c.attr("r").flatMap(CellRef.parse) { base[si] = (f.allText, p.row, p.col) } } }
        guard !base.isEmpty else { return }
        for r in data.children { for c in r.children {
            guard let i = c.children.firstIndex(where: { $0.local == "f" }), c.children[i].attr("t") == "shared", let b = c.children[i].attr("si").flatMap({ base[$0] }), let p = c.attr("r").flatMap(CellRef.parse) else { continue }
            c.children[i] = XNode(c.children[i].name, [], [XNode(text: CellRef.shift(b.0, dr: p.row - b.1, dc: p.col - b.2))])
        } }
    }
    private static func number(_ root: XNode) {
        var row = 0
        for r in root.child("sheetData")?.children ?? [] where r.local == "row" {
            row = r.attr("r").flatMap(Int.init) ?? row + 1; r.set("r", String(row))
            var col = 0
            for c in r.children where c.local == "c" { col = c.attr("r").flatMap(CellRef.parse)?.col ?? col + 1; c.set("r", CellRef.name(row, col)) }
        }
    }

    /// 모든 시트·이름·차트의 참조 글을 바꾼다. rule(그 수식이 든 시트, 참조의 시트 이름, 참조).
    private func remap(_ p: inout OfficePackage, book: XNode, _ rule: @escaping (_ home: Int, _ sheet: String?, _ ref: CellRef.Ref) -> (sheet: String?, text: String)?) throws {
        for (i, sh) in sheets.enumerated() where !sh.part.isEmpty {
            guard let d = p.xmlIfPresent(sh.part) else { continue }
            func fix(_ n: XNode) { let t = n.allText, u = CellRef.map(t) { rule(i, $0, $1) }; if t != u { n.children = [XNode(text: u)] } }
            if let data = d.root.child("sheetData") { Self.number(d.root); Self.unshareAll(data); for r in data.children { for c in r.children { if let f = c.child("f") { fix(f) } } } }
            for cf in d.root.all("conditionalFormatting") { for r in cf.all("cfRule") { r.all("formula").forEach(fix) } }
            for v in d.root.child("dataValidations")?.all("dataValidation") ?? [] { for n in v.elements where n.local.hasPrefix("formula") { fix(n) } }
            for h in d.root.child("hyperlinks")?.all("hyperlink") ?? [] { if let l = h.attr("location") { h.set("location", CellRef.map(l) { rule(i, $0, $1) }) } }
            try p.zip.write(sh.part, d.data())
            // 이 시트에 놓인 차트
            for (_, r) in p.rels(sh.part) where r.type == "drawing" { for (_, c) in p.rels(r.target) where c.type == "chart" {
                guard let x = p.xmlIfPresent(c.target) else { continue }
                x.root.walk { if $0.local == "f" { fix($0) } }
                try p.zip.write(c.target, x.data())
            } }
        }
        for n in book.child("definedNames")?.all("definedName") ?? [] {
            let home = n.attr("localSheetId").flatMap(Int.init) ?? -1, t = n.allText, u = CellRef.map(t) { rule(home, $0, $1) }
            if t != u { n.children = [XNode(text: u)] }
        }
    }

    /// 행(열)을 at 앞에 n 개 넣거나(n > 0), at 부터 −n 개 지운다.
    func slide(_ s: Int, row: Bool, at: Int, by n: Int, cursor: Cursor) throws {
        let part = sheets[s].part, name = sheets[s].name
        let moved = memos(s).compactMap { m -> CellMemo? in
            var m = m
            guard let (p, _) = CellRef.slide(row ? m.row : m.col, row ? m.row : m.col, at: at, by: n) else { return nil }
            let was = (m.row, m.col)
            if row { m.row = p } else { m.col = p }
            // 자리가 바뀐 메모는 원문의 주소도 새로 적어야 한다.
            if was != (m.row, m.col) {
                m.note = m.note.map { let c = $0.copy(); c.set("ref", CellRef.name(m.row, m.col)); return c }
                m.items = m.items.map { var i = $0; i.node = i.node.map { let c = $0.copy(); c.set("ref", CellRef.name(m.row, m.col)); return c }; return i }
            }
            return m
        }
        let hadMemos = !memos(s).isEmpty
        try restructure(cursor) { p in
            let d0 = try p.xml(part)
            if let last = d0.root.child("sheetData")?.children.last(where: { $0.local == "row" })?.attr("r").flatMap(Int.init), row, n > 0, last + n > CellRef.maxRow { throw ZipError("맨 아래 행까지 차 있어 넣을 수 없습니다") }
            for r in d0.root.child("sheetData")?.children ?? [] { for c in r.children { if let f = c.child("f"), f.attr("t") == "array", let b = f.attr("ref").flatMap(CellRef.box) {
                let (lo, hi) = row ? (b.r0, b.r1) : (b.c0, b.c1)
                if n > 0 ? lo < at && at <= hi : at <= hi && at - n - 1 >= lo && !(at <= lo && at - n - 1 >= hi) { throw ZipError("배열 수식의 일부만 옮길 수 없습니다") }
            } } }
            let wb = try p.xml(mainPart)
            try remap(&p, book: wb.root) { home, sh, r in
                guard sh.map({ $0.caseInsensitiveCompare(name) == .orderedSame }) ?? (home == s), let t = CellRef.slide(r, row: row, at: at, by: n) else { return nil }
                return (sh, t)
            }
            try p.zip.write(mainPart, wb.data())
            let d = try p.xml(part), root = d.root, data = root.child("sheetData")
            func ref(_ n: XNode, _ a: String) -> Bool { guard let t = n.attr(a) else { return true }; let u = CellRef.slide(list: t, row: row, at: at, by: n2); n.set(a, u); return !u.isEmpty }
            let n2 = n
            // 칸 옮기기
            if row {
                data?.children = (data?.children ?? []).compactMap { r in
                    guard r.local == "row", let k = r.attr("r").flatMap(Int.init) else { return r }
                    guard let (q, _) = CellRef.slide(k, k, at: at, by: n) else { return nil }
                    if q != k { r.set("r", String(q)); for c in r.children where c.local == "c" { if let x = c.attr("r").flatMap(CellRef.parse) { c.set("r", CellRef.name(q, x.col)) } } }
                    return r
                }
            } else {
                for r in data?.children ?? [] where r.local == "row" {
                    r.set("spans", nil)
                    r.children = r.children.compactMap { c in
                        guard c.local == "c", let x = c.attr("r").flatMap(CellRef.parse) else { return c }
                        guard let (q, _) = CellRef.slide(x.col, x.col, at: at, by: n), q <= CellRef.maxCol else { return nil }
                        c.set("r", CellRef.name(x.row, q)); return c
                    }
                }
                if let cols = root.child("cols") {
                    var l: [XNode] = []
                    for c in cols.all("col") {
                        guard let a = c.attr("min").flatMap(Int.init), let b = c.attr("max").flatMap(Int.init), let (x, y) = CellRef.slide(a, b, at: at, by: n), x <= CellRef.maxCol else { continue }
                        c.set("min", String(x)); c.set("max", String(min(y, CellRef.maxCol))); l.append(c)
                    }
                    cols.children = l
                    if l.isEmpty { root.put("cols", nil, order: sheetOrder) }
                }
            }
            for r in data?.children ?? [] { for c in r.children { if let f = c.child("f"), f.attr("ref") != nil { _ = ref(f, "ref") } } }
            if let m = root.child("mergeCells") {
                m.children = m.all("mergeCell").filter { ref($0, "ref") && ($0.attr("ref") ?? "").contains(":") }
                m.set("count", String(m.children.count)); if m.children.isEmpty { root.put("mergeCells", nil, order: sheetOrder) }
            }
            root.children.removeAll { $0.local == "conditionalFormatting" && !ref($0, "sqref") }
            if let v = root.child("dataValidations") { v.children = v.elements.filter { ref($0, "sqref") }; v.set("count", String(v.children.count)); if v.children.isEmpty { root.put("dataValidations", nil, order: sheetOrder) } }
            if let h = root.child("hyperlinks") { h.children = h.elements.filter { ref($0, "ref") }; if h.children.isEmpty { root.put("hyperlinks", nil, order: sheetOrder) } }
            if let a = root.child("autoFilter"), !ref(a, "ref") { root.put("autoFilter", nil, order: sheetOrder) }
            root.put("sortState", nil, order: sheetOrder)
            if let b = root.child(row ? "rowBreaks" : "colBreaks") {
                b.children = b.all("brk").compactMap { x in
                    guard let k = x.attr("id").flatMap(Int.init), let (q, _) = CellRef.slide(k, k, at: at, by: n) else { return nil }
                    x.set("id", String(q)); return x
                }
                b.set("count", String(b.children.count)); b.set("manualBreakCount", String(b.children.count))
            }
            for v in root.child("sheetViews")?.all("sheetView") ?? [] {
                for x in v.all("selection") { if let t = x.attr("sqref") { let u = CellRef.slide(list: t, row: row, at: at, by: n); x.set("sqref", u.isEmpty ? "A1" : u) }; if let t = x.attr("activeCell") { let u = CellRef.slide(list: t, row: row, at: at, by: n); x.set("activeCell", u.isEmpty ? "A1" : u) } }
                if let pane = v.child("pane"), pane.attr("state")?.hasPrefix("frozen") == true, let k = pane.attr(row ? "ySplit" : "xSplit").flatMap(Double.init).map(Int.init), at <= k {
                    let q = max(0, n > 0 ? k + n : k + max(n, at - k - 1)); pane.set(row ? "ySplit" : "xSplit", String(q))
                }
            }
            // 표
            for (_, t) in p.rels(part) where t.type == "table" {
                guard let x = p.xmlIfPresent(t.target) else { continue }
                if !row, let b = x.root.attr("ref").flatMap(CellRef.box), let tc = x.root.child("tableColumns") {
                    var l = tc.all("tableColumn")
                    if n < 0 { l = l.enumerated().filter { !(at...(at - n - 1)).contains(b.c0 + $0.offset) }.map(\.element) }
                    else if at > b.c0, at <= b.c1 {
                        var id = l.compactMap { $0.attr("id").flatMap(Int.init) }.max() ?? 0
                        for k in 0..<n { id += 1; l.insert(XNode(x.root.prefix + "tableColumn", [("id", String(id)), ("name", "열\(id)")]), at: at - b.c0 + k) }
                    }
                    tc.children = l; tc.set("count", String(l.count))
                    // 새 열의 제목 칸에도 같은 이름이 있어야 한다.
                    if n > 0, at > b.c0, at <= b.c1, let r = data?.children.first(where: { $0.attr("r") == String(b.r0) }) {
                        for k in 0..<n {
                            let c = XNode(root.prefix + "c", [("r", CellRef.name(b.r0, at + k)), ("t", "inlineStr")], [XNode(root.prefix + "is", [], [XNode(root.prefix + "t", [], [XNode(text: l[at - b.c0 + k].attr("name") ?? "")])])])
                            r.children.insert(c, at: r.children.firstIndex { ($0.attr("r").flatMap(CellRef.parse)?.col ?? 0) > at + k } ?? r.children.count)
                        }
                    }
                }
                _ = ref(x.root, "ref"); if let a = x.root.child("autoFilter") { _ = ref(a, "ref") }
                if (x.root.attr("ref") ?? "").isEmpty { throw ZipError("표 전체를 지우려면 먼저 ‘표 풀기’를 하십시오") }
                try p.zip.write(t.target, x.data())
            }
            // 그림·차트의 자리
            if let g = p.related(part, "drawing"), let x = p.xmlIfPresent(g) {
                for a in x.root.elements where a.local.hasSuffix("Anchor") && a.attr("editAs") != "absolute" {
                    for m in [a.child("from"), a.child("to")].compactMap({ $0 }) {
                        guard let e = m.child(row ? "row" : "col"), let k = Int(e.allText) else { continue }
                        let q = CellRef.slide(k + 1, k + 1, at: at, by: n)?.0 ?? at
                        e.children = [XNode(text: String(max(0, q - 1)))]
                    }
                }
                try p.zip.write(g, x.data())
            }
            try p.zip.write(part, d.data())
        }
        if hadMemos { replaceMemos(s, moved) }
    }

    // MARK: 시트

    static func checkName(_ n: String, among l: [String]) throws -> String {
        let t = n.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, t.count <= 31, t.rangeOfCharacter(from: CharacterSet(charactersIn: "\\/?*[]:")) == nil, !t.hasPrefix("'"), !t.hasSuffix("'") else { throw ZipError("시트 이름은 31자까지이고 \\ / ? * [ ] : 를 쓸 수 없습니다") }
        guard !l.contains(where: { $0.caseInsensitiveCompare(t) == .orderedSame }) else { throw ZipError("같은 이름의 시트가 있습니다") }
        return t
    }
    private func freshName(_ stem: String) -> String { var n = 1; while sheets.contains(where: { $0.name.caseInsensitiveCompare("\(stem)\(n)") == .orderedSame }) { n += 1 }; return "\(stem)\(n)" }
    private static func newID(_ list: XNode) -> String { String((list.all("sheet").compactMap { $0.attr("sheetId").flatMap(Int.init) }.max() ?? 0) + 1) }
    private static func relName(_ root: XNode) -> String {
        if let a = root.attrs.first(where: { $0.value.hasSuffix("/relationships") && $0.name.hasPrefix("xmlns:") }) { return String(a.name.dropFirst(6)) + ":id" }
        root.set("xmlns:r", "http://schemas.openxmlformats.org/officeDocument/2006/relationships"); return "r:id"
    }

    /// 시트 순서가 바뀌면 이름의 localSheetId 와 보고 있던 시트 번호도 따라가야 한다.
    private static func renumber(_ root: XNode, _ to: (Int) -> Int?) {
        if let d = root.child("definedNames") {
            d.children = d.elements.filter { n in
                guard let k = n.attr("localSheetId").flatMap(Int.init) else { return true }
                guard let q = to(k) else { return false }
                n.set("localSheetId", String(q)); return true
            }
            if d.children.isEmpty { root.put("definedNames", nil, order: bookOrder) }
        }
        for v in root.child("bookViews")?.all("workbookView") ?? [] { v.set("activeTab", nil); v.set("firstSheet", nil) }
    }

    /// 새 시트를 i 뒤에. 새 시트의 번호를 준다.
    func addSheet(after i: Int, cursor: Cursor) throws -> Int {
        let name = freshName("시트")
        try editBook(cursor) { root, p in
            let part = Self.free(p, dir + "worksheets/sheet", "xml")
            let m = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
            try p.zip.write(part, XDocument(root: XNode("worksheet", [("xmlns", m)], [XNode("sheetData"), XNode("pageMargins", [("left", "0.7"), ("right", "0.7"), ("top", "0.75"), ("bottom", "0.75"), ("header", "0.3"), ("footer", "0.3")])])).data())
            try p.setContentType(part, "application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml")
            let id = try p.addRel(mainPart, type: "worksheet", target: part)
            let l = root.child("sheets")!
            l.children = l.elements
            l.children.insert(XNode(l.prefix + "sheet", [("name", name), ("sheetId", Self.newID(l)), (Self.relName(root), id)]), at: i + 1)
            Self.renumber(root) { $0 > i ? $0 + 1 : $0 }
        }
        return i + 1
    }
    func duplicateSheet(_ i: Int, cursor: Cursor) throws -> Int {
        let base = String(sheets[i].name.prefix(24)); var n = 2
        while sheets.contains(where: { $0.name == "\(base) (\(n))" }) { n += 1 }
        let src = sheets[i], keep = memos(i)
        try editBook(cursor) { root, p in
            let part = Self.free(p, dir + "worksheets/sheet", "xml")
            let d = try p.xml(src.part)
            for v in d.root.child("sheetViews")?.all("sheetView") ?? [] { v.set("tabSelected", nil) }
            // 메모·표는 한 시트의 것이라 나눠 쓸 수 없다. 메모는 아래에서 다시 달고, 표는 보통 칸으로 둔다.
            d.root.put("legacyDrawing", nil, order: sheetOrder); d.root.put("tableParts", nil, order: sheetOrder); d.root.put("oleObjects", nil, order: sheetOrder); d.root.put("controls", nil, order: sheetOrder)
            try p.zip.write(part, d.data())
            try p.setContentType(part, "application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml")
            for (id, r) in p.rels(src.part) where !["comments", "threadedComment", "vmlDrawing", "table", "oleObject", "control"].contains(r.type) {
                var target = r.target
                if r.type == "drawing" {
                    target = Self.free(p, dir + "drawings/drawing", "xml")
                    try p.zip.write(target, p.zip.read(r.target)); try p.setContentType(target, "application/vnd.openxmlformats-officedocument.drawing+xml")
                    for (cid, c) in p.rels(r.target) {
                        var t = c.target
                        if c.type == "chart" { t = Self.free(p, dir + "charts/chart", "xml"); try p.zip.write(t, p.zip.read(c.target)); try p.setContentType(t, "application/vnd.openxmlformats-officedocument.drawingml.chart+xml") }
                        try p.putRel(target, id: cid, type: c.type, target: t, external: c.external)
                    }
                }
                try p.putRel(part, id: id, type: r.type, target: target, external: r.external)
            }
            let id = try p.addRel(mainPart, type: "worksheet", target: part), l = root.child("sheets")!
            l.children = l.elements
            l.children.insert(XNode(l.prefix + "sheet", [("name", "\(base) (\(n))"), ("sheetId", Self.newID(l)), (Self.relName(root), id)]), at: i + 1)
            Self.renumber(root) { $0 > i ? $0 + 1 : $0 }
        }
        if !keep.isEmpty {
            replaceMemos(i + 1, keep.map { m in var m = m; m.note = nil; m.items = m.items.map { var x = $0; if m.threaded { x.id = MemoText.guid(); x.node = nil }; return x }; return m })
        }
        return i + 1
    }
    func deleteSheet(_ i: Int, cursor: Cursor) throws {
        let gone = sheets[i]
        guard sheets.enumerated().contains(where: { $0.offset != i && !$0.element.hidden }) else { throw ZipError("보이는 시트가 하나는 있어야 합니다") }
        try editBook(cursor) { root, p in
            try remap(&p, book: root) { _, sh, r in sh?.caseInsensitiveCompare(gone.name) == .orderedSame && r != CellRef.Ref() ? (nil, "#REF!") : nil }
            let l = root.child("sheets")!, x = l.all("sheet")[i]
            if let id = x.prefixedAttr("id") { try p.removeRel(mainPart, id: id) }
            l.children.removeAll { $0 === x }
            Self.renumber(root) { $0 == i ? nil : $0 > i ? $0 - 1 : $0 }
            if !gone.part.isEmpty { p.zip.remove(gone.part); p.zip.remove(OfficePackage.relsPath(gone.part)); try p.setContentType(gone.part, nil) }
        }
    }
    func renameSheet(_ i: Int, _ raw: String, cursor: Cursor) throws {
        let old = sheets[i].name, name = try Self.checkName(raw, among: sheets.enumerated().filter { $0.offset != i }.map(\.element.name))
        guard name != old else { return }
        try editBook(cursor) { root, p in
            try remap(&p, book: root) { _, sh, r in sh?.caseInsensitiveCompare(old) == .orderedSame ? (name, r.text) : nil }
            root.child("sheets")!.all("sheet")[i].set("name", name)
        }
    }
    func moveSheet(_ i: Int, to j: Int, cursor: Cursor) throws {
        guard sheets.indices.contains(j), i != j else { return }
        try editBook(cursor) { root, _ in
            let l = root.child("sheets")!
            var k = l.all("sheet"); let x = k.remove(at: i); k.insert(x, at: j); l.children = k
            var order = Array(sheets.indices); order.insert(order.remove(at: i), at: j)
            Self.renumber(root) { order.firstIndex(of: $0) }
        }
    }
    func hideSheet(_ i: Int, _ on: Bool, cursor: Cursor) throws { try editBook(cursor) { root, _ in root.child("sheets")!.all("sheet")[i].set("state", on ? "hidden" : nil); Self.renumber(root) { $0 } } }
    func tabColor(_ i: Int, _ c: UInt32?, cursor: Cursor) throws {
        try edit(i, cursor) { r, _ in
            let p = r.ensure("sheetPr", order: sheetOrder)
            p.put("tabColor", c.map { XNode(r.prefix + "tabColor", [("rgb", "FF" + Num.hex($0))]) }, order: ["tabColor", "outlinePr", "pageSetUpPr"])
        }
    }
    func isProtected(_ i: Int) -> Bool { sheetRoot(i)?.child("sheetProtection").map { ["1", "true"].contains($0.attr("sheet") ?? "") } ?? false }
    func protect(_ i: Int, _ on: Bool, cursor: Cursor) throws {
        if !on, let n = sheetRoot(i)?.child("sheetProtection"), n.attr("password") != nil || n.attr("hashValue") != nil { throw ZipError("암호로 보호된 시트입니다. 암호를 건 프로그램에서 풀어 주십시오.") }
        try edit(i, cursor) { r, _ in r.put("sheetProtection", on ? XNode(r.prefix + "sheetProtection", [("sheet", "1"), ("objects", "1"), ("scenarios", "1")]) : nil, order: sheetOrder) }
    }

    // MARK: 칸 합치기, 행·열

    func merges(_ s: Int) -> [Area] { (sheetRoot(s)?.child("mergeCells")?.all("mergeCell") ?? []).compactMap { $0.attr("ref").flatMap(CellRef.box) }.map { Area(rows: $0.r0...$0.r1, cols: $0.c0...$0.c1) } }
    private static func hits(_ a: Area, _ b: Area) -> Bool { a.rows.overlaps(b.rows) && a.cols.overlaps(b.cols) }
    /// 합치기(이미 합친 칸이 걸리면 풀기). 왼쪽 위 칸의 내용만 남는다.
    func merge(_ s: Int, _ a: Area, center: Bool, cursor: Cursor) throws -> Bool {
        let has = merges(s).contains { Self.hits($0, a) }
        try edit(s, cursor) { r, _ in
            let m = r.ensure("mergeCells", order: sheetOrder)
            m.children = m.all("mergeCell").filter { n in n.attr("ref").flatMap(CellRef.box).map { !Self.hits(Area(rows: $0.r0...$0.r1, cols: $0.c0...$0.c1), a) } ?? false }
            if !has {
                m.children.append(XNode(r.prefix + "mergeCell", [("ref", CellRef.area(a.rows, a.cols))]))
                for row in r.child("sheetData")?.children ?? [] { for c in row.children where c.local == "c" {
                    guard let p = c.attr("r").flatMap(CellRef.parse), a.rows.contains(p.row), a.cols.contains(p.col), (p.row, p.col) != (a.rows.lowerBound, a.cols.lowerBound) else { continue }
                    c.children = []; c.set("t", nil)
                } }
            }
            m.set("count", String(m.children.count))
            if m.children.isEmpty { r.put("mergeCells", nil, order: sheetOrder) }
        }
        return !has
    }
    private static func row(_ root: XNode, _ n: Int) -> XNode {
        let d = root.child("sheetData")!
        if let r = d.children.first(where: { $0.attr("r") == String(n) }) { return r }
        let r = XNode(root.prefix + "row", [("r", String(n))])
        d.children.insert(r, at: d.children.firstIndex { ($0.attr("r").flatMap(Int.init) ?? 0) > n } ?? d.children.count)
        return r
    }
    /// 열 구간을 한 열씩 나눠 고친다.
    private static func eachCol(_ root: XNode, _ cols: ClosedRange<Int>, _ f: (XNode) -> Void) {
        let c = root.ensure("cols", order: sheetOrder)
        var out: [XNode] = [], covered = Set<Int>()
        for n in c.all("col") {
            guard let a = n.attr("min").flatMap(Int.init), let b = n.attr("max").flatMap(Int.init), a <= b else { continue }
            guard cols.overlaps(a...b) else { out.append(n); continue }
            if a < cols.lowerBound { let x = n.copy(); x.set("max", String(cols.lowerBound - 1)); out.append(x) }
            for k in max(a, cols.lowerBound)...min(b, cols.upperBound) { let x = n.copy(); x.set("min", String(k)); x.set("max", String(k)); f(x); out.append(x); covered.insert(k) }
            if b > cols.upperBound { let x = n.copy(); x.set("min", String(cols.upperBound + 1)); out.append(x) }
        }
        for k in cols where !covered.contains(k) { let x = XNode(root.prefix + "col", [("min", String(k)), ("max", String(k)), ("width", root.child("sheetFormatPr")?.attr("defaultColWidth") ?? "8.43")]); f(x); out.append(x) }
        c.children = out.sorted { (Int($0.attr("min") ?? "") ?? 0) < (Int($1.attr("min") ?? "") ?? 0) }
    }
    func rowHeight(_ s: Int, _ rows: ClosedRange<Int>, _ pt: Double?, cursor: Cursor) throws {
        try edit(s, cursor) { r, _ in Self.number(r); for n in rows { let x = Self.row(r, n); x.set("ht", pt.map { String(format: "%.2f", min(409, max(1, $0))) }); x.set("customHeight", pt == nil ? nil : "1") } }
    }
    func colWidth(_ s: Int, _ cols: ClosedRange<Int>, _ chars: Double, cursor: Cursor) throws {
        try edit(s, cursor) { r, _ in Self.eachCol(r, cols) { $0.set("width", String(format: "%.2f", min(255, max(1, chars)))); $0.set("customWidth", "1"); $0.set("hidden", nil) } }
    }
    func hide(_ s: Int, rows: ClosedRange<Int>? = nil, cols: ClosedRange<Int>? = nil, _ on: Bool, cursor: Cursor) throws {
        try edit(s, cursor) { r, _ in
            Self.number(r)
            if let rows { if on { for n in rows { Self.row(r, n).set("hidden", "1") } } else { for x in r.child("sheetData")?.children ?? [] where rows.contains(x.attr("r").flatMap(Int.init) ?? 0) { x.set("hidden", nil) } } }
            if let cols { Self.eachCol(r, cols) { $0.set("hidden", on ? "1" : nil); if !on, Double($0.attr("width") ?? "0") ?? 0 < 0.5 { $0.set("width", "8.43") } } }
        }
    }
    /// 묶음(윤곽) 한 단계 더하기·빼기.
    func outline(_ s: Int, rows: ClosedRange<Int>? = nil, cols: ClosedRange<Int>? = nil, _ d: Int, cursor: Cursor) throws {
        try edit(s, cursor) { r, _ in
            Self.number(r)
            func bump(_ x: XNode) { let n = max(0, min(7, (x.attr("outlineLevel").flatMap(Int.init) ?? 0) + d)); x.set("outlineLevel", n == 0 ? nil : String(n)); if n == 0 { x.set("hidden", nil) } }
            let f = r.ensure("sheetFormatPr", order: sheetOrder); if f.attr("defaultRowHeight") == nil { f.set("defaultRowHeight", "15") }
            if let rows { for n in rows { bump(Self.row(r, n)) }; f.set("outlineLevelRow", String(r.child("sheetData")!.children.compactMap { $0.attr("outlineLevel").flatMap(Int.init) }.max() ?? 0)) }
            if let cols { Self.eachCol(r, cols, bump); f.set("outlineLevelCol", String(r.child("cols")!.children.compactMap { $0.attr("outlineLevel").flatMap(Int.init) }.max() ?? 0)) }
        }
    }

    // MARK: 보기

    private static func view(_ r: XNode) -> XNode {
        let l = r.ensure("sheetViews", order: sheetOrder)
        if let v = l.child("sheetView") { return v }
        let v = XNode(r.prefix + "sheetView", [("workbookViewId", "0")]); l.children.append(v); return v
    }
    /// 이 칸의 위·왼쪽을 고정한다. (1,1) 이면 푼다.
    func freeze(_ s: Int, row: Int, col: Int, cursor: Cursor) throws {
        try edit(s, cursor) { r, _ in
            let v = Self.view(r)
            v.children.removeAll { $0.local == "pane" || $0.local == "selection" }
            guard row > 1 || col > 1 else { return }
            let where_ = row > 1 && col > 1 ? "bottomRight" : row > 1 ? "bottomLeft" : "topRight"
            let p = XNode(r.prefix + "pane")
            if col > 1 { p.set("xSplit", String(col - 1)) }
            if row > 1 { p.set("ySplit", String(row - 1)) }
            p.set("topLeftCell", CellRef.name(row, col)); p.set("activePane", where_); p.set("state", "frozen")
            v.children.insert(p, at: 0)
        }
    }
    func viewFlag(_ s: Int, _ name: String) -> Bool { ["1", "true"].contains(sheetRoot(s)?.child("sheetViews")?.child("sheetView")?.attr(name) ?? (name == "showGridLines" ? "1" : "0")) }
    func setViewFlag(_ s: Int, _ name: String, _ on: Bool, cursor: Cursor) throws {
        try edit(s, cursor) { r, _ in Self.view(r).set(name, on == (name == "showGridLines") ? nil : on ? "1" : "0") }
    }

    // MARK: 필터

    func filterArea(_ s: Int) -> Area? { sheetRoot(s)?.child("autoFilter")?.attr("ref").flatMap(CellRef.box).map { Area(rows: $0.r0...$0.r1, cols: $0.c0...$0.c1) } }
    enum Rule: Equatable { case values(Set<String>), custom(String, String) }
    /// 필터를 걸거나(새 범위) 푼다.
    func setFilter(_ s: Int, _ a: Area?, cursor: Cursor) throws {
        try restructure(cursor) { p in
            let d = try p.xml(sheets[s].part), r = d.root
            r.put("autoFilter", a.map { XNode(r.prefix + "autoFilter", [("ref", CellRef.area($0.rows, $0.cols))]) }, order: sheetOrder)
            if a == nil { for x in r.child("sheetData")?.children ?? [] { x.set("hidden", nil) } }
            try p.zip.write(sheets[s].part, d.data())
            let b = try p.xml(mainPart)
            Self.setName(b.root, "_xlnm._FilterDatabase", local: s, a.map { CellRef.quoted(sheets[s].name) + "!" + CellRef.area($0.rows, $0.cols, abs: true) }, hidden: true)
            try p.zip.write(mainPart, b.data())
        }
    }
    /// 한 열의 조건을 바꾸고 보일 행을 다시 정한다. shows(행) 은 모든 열의 조건을 본 결과.
    func applyFilter(_ s: Int, col: Int, _ rule: Rule?, shows: (Int) -> Bool, cursor: Cursor) throws {
        guard let a = filterArea(s) else { return }
        try edit(s, cursor) { r, _ in
            Self.number(r)
            guard let f = r.child("autoFilter") else { return }
            let id = String(col - a.cols.lowerBound), q = r.prefix
            f.children.removeAll { $0.local == "filterColumn" && $0.attr("colId") == id }
            if let rule {
                let k: XNode
                switch rule {
                case .values(let v):
                    k = XNode(q + "filters", v.contains("") ? [("blank", "1")] : [], v.filter { !$0.isEmpty }.sorted().map { XNode(q + "filter", [("val", $0)]) })
                case .custom(let op, let v): k = XNode(q + "customFilters", [], [XNode(q + "customFilter", (op == "equal" ? [] : [("operator", op)]) + [("val", v)])])
                }
                f.children.insert(XNode(q + "filterColumn", [("colId", id)], [k]), at: f.children.firstIndex { ($0.attr("colId").flatMap(Int.init) ?? 0) > col - a.cols.lowerBound } ?? f.children.count)
            }
            for n in a.rows.dropFirst() { let on = shows(n); if on { r.child("sheetData")?.children.first { $0.attr("r") == String(n) }?.set("hidden", nil) } else { Self.row(r, n).set("hidden", "1") } }
        }
    }
    /// 지금 걸린 조건들(열 → 조건).
    func filterRules(_ s: Int) -> [Int: Rule] {
        guard let a = filterArea(s) else { return [:] }
        var out: [Int: Rule] = [:]
        for f in sheetRoot(s)?.child("autoFilter")?.all("filterColumn") ?? [] {
            guard let k = f.attr("colId").flatMap(Int.init) else { continue }
            if let v = f.child("filters") { out[a.cols.lowerBound + k] = .values(Set(v.all("filter").compactMap { $0.attr("val") } + (v.attr("blank") == "1" ? [""] : []))) }
            else if let c = f.child("customFilters")?.child("customFilter") { out[a.cols.lowerBound + k] = .custom(c.attr("operator") ?? "equal", c.attr("val") ?? "") }
        }
        return out
    }

    // MARK: 이름

    static func setName(_ root: XNode, _ name: String, local: Int?, _ text: String?, hidden: Bool = false) {
        let d = root.ensure("definedNames", order: bookOrder)
        d.children.removeAll { $0.attr("name")?.caseInsensitiveCompare(name) == .orderedSame && $0.attr("localSheetId").flatMap(Int.init) == local }
        if let text {
            let n = XNode(d.prefix + "definedName", [("name", name)], [XNode(text: text)])
            if let local { n.set("localSheetId", String(local)) }
            if hidden { n.set("hidden", "1") }
            d.children.append(n)
        }
        if d.children.isEmpty { root.put("definedNames", nil, order: bookOrder) }
    }
    var names: [(name: String, text: String)] {
        ((try? package.xml(mainPart))?.root.child("definedNames")?.all("definedName") ?? []).filter { !($0.attr("name") ?? "_xlnm").hasPrefix("_xlnm") && $0.attr("hidden") != "1" }.map { ($0.attr("name") ?? "", $0.allText) }
    }
    func define(_ name: String, _ text: String?, cursor: Cursor) throws {
        if text != nil {
            guard name.range(of: "^[A-Za-z_가-힣\\\\][A-Za-z0-9_.가-힣]*$", options: .regularExpression) != nil, CellRef.parse(name) == nil, !["R", "C", "r", "c"].contains(name) else { throw ZipError("이름은 글자나 밑줄로 시작하고 띄어 쓸 수 없으며, 칸 주소처럼 생기면 안 됩니다") }
        }
        try editBook(cursor) { r, _ in Self.setName(r, name, local: nil, text) }
    }
    func printName(_ s: Int, area: Bool, _ text: String?, cursor: Cursor) throws {
        try editBook(cursor) { r, _ in Self.setName(r, area ? "_xlnm.Print_Area" : "_xlnm.Print_Titles", local: s, text.map { CellRef.quoted(sheets[s].name) + "!" + $0 }) }
    }

    // MARK: 쪽 설정

    func margins(_ s: Int, _ inch: [String: String], cursor: Cursor) throws {
        try edit(s, cursor) { r, _ in
            let m = r.ensure("pageMargins", order: sheetOrder)
            for (k, d) in [("left", "0.7"), ("right", "0.7"), ("top", "0.75"), ("bottom", "0.75"), ("header", "0.3"), ("footer", "0.3")] { m.set(k, inch[k] ?? m.attr(k) ?? d) }
        }
    }
    func pageSetup(_ s: Int, _ set: [String: String?], fit: Bool? = nil, cursor: Cursor) throws {
        try edit(s, cursor) { r, _ in
            let p = r.ensure("pageSetup", order: sheetOrder)
            for (k, v) in set { p.set(k, v) }
            if let fit { r.ensure("sheetPr", order: sheetOrder).put("pageSetUpPr", fit ? XNode(r.prefix + "pageSetUpPr", [("fitToPage", "1")]) : nil, order: ["tabColor", "outlinePr", "pageSetUpPr"]) }
        }
    }
    func pageBreak(_ s: Int, row: Int, cursor: Cursor) throws -> Bool {
        var on = false
        try edit(s, cursor) { r, _ in
            let b = r.ensure("rowBreaks", order: sheetOrder), id = String(row - 1)
            if b.all("brk").contains(where: { $0.attr("id") == id }) { b.children.removeAll { $0.attr("id") == id } }
            else { b.children = (b.all("brk") + [XNode(r.prefix + "brk", [("id", id), ("max", "16383"), ("man", "1")])]).sorted { (Int($0.attr("id") ?? "") ?? 0) < (Int($1.attr("id") ?? "") ?? 0) }; on = true }
            b.set("count", String(b.children.count)); b.set("manualBreakCount", String(b.children.count))
            if b.children.isEmpty { r.put("rowBreaks", nil, order: sheetOrder) }
        }
        return on
    }
    func headerFooter(_ s: Int) -> (header: String, footer: String) { let h = sheetRoot(s)?.child("headerFooter"); return (h?.child("oddHeader")?.allText ?? "", h?.child("oddFooter")?.allText ?? "") }
    func setHeaderFooter(_ s: Int, header: String, footer: String, cursor: Cursor) throws {
        try edit(s, cursor) { r, _ in
            let old = r.child("headerFooter"), q = r.prefix
            let kids = [("oddHeader", header), ("oddFooter", footer)].filter { !$0.1.isEmpty }.map { XNode(q + $0.0, [], [XNode(text: $0.1)]) }
            r.put("headerFooter", kids.isEmpty ? nil : XNode(q + "headerFooter", (old?.attrs ?? []).filter { $0.name.hasPrefix("alignWith") || $0.name.hasPrefix("scaleWith") }.map { ($0.name, $0.value) }, kids), order: sheetOrder)
        }
    }

    // MARK: 링크·유효성·조건부 서식·표

    func link(_ s: Int, _ row: Int, _ col: Int) -> String? {
        guard let h = sheetRoot(s)?.child("hyperlinks")?.all("hyperlink").first(where: { $0.attr("ref").flatMap(CellRef.box).map { ($0.r0...$0.r1).contains(row) && ($0.c0...$0.c1).contains(col) } ?? false }) else { return nil }
        if let id = h.prefixedAttr("id"), let r = package.rels(sheets[s].part)[id] { return r.target }
        return h.attr("location").map { "#" + $0 }
    }
    /// 주소(https://…, mailto:) 나 문서 안 자리(#시트1!A1). 빈 글이면 지운다.
    func setLink(_ s: Int, _ row: Int, _ col: Int, _ target: String, cursor: Cursor) throws {
        let part = sheets[s].part, name = CellRef.name(row, col)
        try restructure(cursor) { p in
            var id: String?
            if !target.isEmpty, !target.hasPrefix("#") { id = try p.addExternalRel(part, type: "hyperlink", target: target) }
            let d = try p.xml(part), r = d.root, h = r.ensure("hyperlinks", order: sheetOrder)
            h.children.removeAll { $0.attr("ref") == name }
            if !target.isEmpty {
                let n = XNode(r.prefix + "hyperlink", [("ref", name)])
                if let id { if !r.attrs.contains(where: { $0.name == "xmlns:r" }) { r.set("xmlns:r", "http://schemas.openxmlformats.org/officeDocument/2006/relationships") }; n.set("r:id", id) } else { n.set("location", String(target.dropFirst())) }
                h.children.append(n)
            }
            if h.children.isEmpty { r.put("hyperlinks", nil, order: sheetOrder) }
            try p.zip.write(part, d.data())
        }
    }
    /// 목록이면 list 에 쉼표로, 숫자면 lo...hi. 둘 다 nil 이면 지운다.
    func validate(_ s: Int, _ a: Area, list: String? = nil, range: (Double, Double)? = nil, cursor: Cursor) throws {
        try edit(s, cursor) { r, _ in
            let v = r.ensure("dataValidations", order: sheetOrder), q = r.prefix, me = CellRef.area(a.rows, a.cols)
            v.children = v.elements.compactMap { n in
                let keep = (n.attr("sqref") ?? "").split(separator: " ").filter { CellRef.box(String($0)).map { !Self.hits(Area(rows: $0.r0...$0.r1, cols: $0.c0...$0.c1), a) } ?? true }
                if keep.isEmpty { return nil }
                n.set("sqref", keep.joined(separator: " ")); return n
            }
            func f(_ n: String, _ t: String) -> XNode { XNode(q + n, [], [XNode(text: t)]) }
            if let list {
                let t = list.hasPrefix("=") ? String(list.dropFirst()) : "\"" + list.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: ",").replacingOccurrences(of: "\"", with: "\"\"") + "\""
                guard t.count <= 257 else { throw ZipError("목록이 너무 깁니다. 칸에 적어 두고 =A1:A9 처럼 범위로 적어 주십시오.") }
                v.children.append(XNode(q + "dataValidation", [("type", "list"), ("allowBlank", "1"), ("showInputMessage", "1"), ("showErrorMessage", "1"), ("sqref", me)], [f("formula1", t)]))
            } else if let (lo, hi) = range {
                v.children.append(XNode(q + "dataValidation", [("type", "decimal"), ("allowBlank", "1"), ("showInputMessage", "1"), ("showErrorMessage", "1"), ("sqref", me)], [f("formula1", Self.trim(lo)), f("formula2", Self.trim(hi))]))
            }
            v.set("count", String(v.children.count)); if v.children.isEmpty { r.put("dataValidations", nil, order: sheetOrder) }
        }
    }
    enum Check { case list([String]), listRef(String), number(Double, Double) }
    func validation(_ s: Int, _ row: Int, _ col: Int) -> Check? {
        for n in sheetRoot(s)?.child("dataValidations")?.elements ?? [] {
            guard (n.attr("sqref") ?? "").split(separator: " ").contains(where: { CellRef.box(String($0)).map { ($0.r0...$0.r1).contains(row) && ($0.c0...$0.c1).contains(col) } ?? false }) else { continue }
            let f = n.child("formula1")?.allText ?? ""
            if n.attr("type") == "list" { return f.hasPrefix("\"") ? .list(f.dropFirst().dropLast().components(separatedBy: ",")) : .listRef(f) }
            if ["decimal", "whole"].contains(n.attr("type") ?? ""), (n.attr("operator") ?? "between") == "between", let a = Double(f), let b = n.child("formula2").flatMap({ Double($0.allText) }) { return .number(a, b) }
        }
        return nil
    }

    enum Cond { case compare(String, String), contains(String), duplicate, top(Int, bottom: Bool), average(above: Bool), bar(UInt32), scale([UInt32]), icons(String) }
    func addCondition(_ s: Int, _ a: Area, _ c: Cond, color: (text: UInt32, fill: UInt32), cursor: Cursor) throws {
        var dxf: Int?
        switch c { case .bar, .scale, .icons: break; default: dxf = 0 }
        try restructure(cursor) { p in
            if dxf != nil, let sp = p.related(mainPart, "styles") {
                let d = try p.xml(sp), r = d.root, q = r.prefix
                let order = ["numFmts", "fonts", "fills", "borders", "cellStyleXfs", "cellXfs", "cellStyles", "dxfs", "tableStyles", "colors", "extLst"]
                let l = r.ensure("dxfs", order: order)
                l.children = l.elements + [XNode(q + "dxf", [], [XNode(q + "font", [], [XNode(q + "color", [("rgb", "FF" + Num.hex(color.text))])]), XNode(q + "fill", [], [XNode(q + "patternFill", [], [XNode(q + "bgColor", [("rgb", "FF" + Num.hex(color.fill))])])])])]
                l.set("count", String(l.children.count)); dxf = l.children.count - 1
                try p.zip.write(sp, d.data())
            }
            let part = sheets[s].part, d = try p.xml(part), r = d.root, q = r.prefix, first = CellRef.name(a.rows.lowerBound, a.cols.lowerBound), me = CellRef.area(a.rows, a.cols)
            let pr = (r.all("conditionalFormatting").flatMap { $0.all("cfRule") }.compactMap { $0.attr("priority").flatMap(Int.init) }.max() ?? 0) + 1
            func f(_ t: String) -> XNode { XNode(q + "formula", [], [XNode(text: t)]) }
            func v(_ t: String, _ x: String? = nil) -> XNode { XNode(q + "cfvo", [("type", t)] + (x.map { [("val", $0)] } ?? [])) }
            func col(_ c: UInt32) -> XNode { XNode(q + "color", [("rgb", "FF" + Num.hex(c))]) }
            let n = XNode(q + "cfRule", [("type", "")])
            if let dxf { n.set("dxfId", String(dxf)) }
            n.set("priority", String(pr))
            switch c {
            case .compare(let op, let x):
                let num = Double(x) != nil || x.hasPrefix("=")
                n.set("type", "cellIs"); n.set("operator", op); n.children = [f(x.hasPrefix("=") ? String(x.dropFirst()) : num ? x : "\"" + x.replacingOccurrences(of: "\"", with: "\"\"") + "\"")]
            case .contains(let x): n.set("type", "containsText"); n.set("operator", "containsText"); n.set("text", x); n.children = [f("NOT(ISERROR(SEARCH(\"\(x.replacingOccurrences(of: "\"", with: "\"\""))\",\(first))))")]
            case .duplicate: n.set("type", "duplicateValues")
            case .top(let k, let bottom): n.set("type", "top10"); n.set("rank", String(k)); if bottom { n.set("bottom", "1") }
            case .average(let above): n.set("type", "aboveAverage"); if !above { n.set("aboveAverage", "0") }
            case .bar(let x): n.set("type", "dataBar"); n.children = [XNode(q + "dataBar", [], [v("min"), v("max"), col(x)])]
            case .scale(let l): n.set("type", "colorScale"); n.children = [XNode(q + "colorScale", [], (l.count == 2 ? [v("min"), v("max")] : [v("min"), v("percentile", "50"), v("max")]) + l.map(col))]
            case .icons(let x): n.set("type", "iconSet"); n.children = [XNode(q + "iconSet", [("iconSet", x)], [v("percent", "0"), v("percent", "33"), v("percent", "67")])]
            }
            r.add(XNode(q + "conditionalFormatting", [("sqref", me)], [n]), order: sheetOrder)
            try p.zip.write(part, d.data())
        }
    }
    /// 고른 범위에 걸린 조건부 서식을 지운다(nil 이면 시트 전체). 지운 규칙 수.
    func clearConditions(_ s: Int, _ a: Area?, cursor: Cursor) throws -> Int {
        var n = 0
        try edit(s, cursor) { r, _ in
            r.children.removeAll { c in
                guard c.local == "conditionalFormatting" else { return false }
                let hit = a == nil || (c.attr("sqref") ?? "").split(separator: " ").contains { CellRef.box(String($0)).map { Self.hits(Area(rows: $0.r0...$0.r1, cols: $0.c0...$0.c1), a!) } ?? false }
                if hit { n += c.all("cfRule").count }
                return hit
            }
        }
        return n
    }
    func conditions(_ s: Int) -> [(area: String, kind: String)] { (sheetRoot(s)?.all("conditionalFormatting") ?? []).flatMap { c in c.all("cfRule").map { (c.attr("sqref") ?? "", $0.attr("type") ?? "") } } }

    func table(at row: Int, _ col: Int, sheet s: Int) -> (part: String, area: Area, name: String)? {
        for (_, r) in package.rels(sheets[s].part) where r.type == "table" {
            if let x = package.xmlIfPresent(r.target), let b = x.root.attr("ref").flatMap(CellRef.box), (b.r0...b.r1).contains(row), (b.c0...b.c1).contains(col) { return (r.target, Area(rows: b.r0...b.r1, cols: b.c0...b.c1), x.root.attr("displayName") ?? "") }
        }
        return nil
    }
    func makeTable(_ s: Int, _ a: Area, style: String, cursor: Cursor) throws {
        guard a.rows.count > 1 else { throw ZipError("제목 줄과 자료가 함께 있어야 합니다") }
        guard !merges(s).contains(where: { Self.hits($0, a) }) else { throw ZipError("합친 칸이 있으면 표로 만들 수 없습니다") }
        for r in a.rows { for c in [a.cols.lowerBound, a.cols.upperBound] where table(at: r, c, sheet: s) != nil { throw ZipError("이미 표가 있는 자리입니다") } }
        // 제목은 비지 않고 겹치지 않는 글이어야 한다.
        var used = Set<String>(), heads: [String] = []
        for c in a.cols {
            var t = (try editText(s, a.rows.lowerBound, c)).replacingOccurrences(of: "\n", with: " "); if t.isEmpty || t.hasPrefix("=") { t = "열\(c - a.cols.lowerBound + 1)" }
            let stem = t; var k = 2
            while used.contains(t.lowercased()) { t = stem + String(k); k += 1 }
            used.insert(t.lowercased()); heads.append(t)
        }
        let part = sheets[s].part, head = a.rows.lowerBound
        try restructure(cursor) { p in
            let tp = Self.free(p, dir + "tables/table", "xml")
            let ids = p.zip.names.filter { $0.contains("tables/") && $0.hasSuffix(".xml") }.compactMap { p.xmlIfPresent($0)?.root.attr("id").flatMap(Int.init) }
            let id = (ids.max() ?? 0) + 1, ref = CellRef.area(a.rows, a.cols)
            let t = XNode("table", [("xmlns", "http://schemas.openxmlformats.org/spreadsheetml/2006/main"), ("id", String(id)), ("name", "표\(id)"), ("displayName", "표\(id)"), ("ref", ref), ("totalsRowShown", "0")], [
                XNode("autoFilter", [("ref", ref)]),
                XNode("tableColumns", [("count", String(heads.count))], heads.enumerated().map { XNode("tableColumn", [("id", String($0.offset + 1)), ("name", $0.element)]) }),
                XNode("tableStyleInfo", [("name", style), ("showFirstColumn", "0"), ("showLastColumn", "0"), ("showRowStripes", "1"), ("showColumnStripes", "0")])])
            try p.zip.write(tp, XDocument(root: t).data())
            try p.setContentType(tp, "application/vnd.openxmlformats-officedocument.spreadsheetml.table+xml")
            let rid = try p.addRel(part, type: "table", target: tp)
            let d = try p.xml(part), r = d.root, q = r.prefix
            Self.number(r)
            let row = Self.row(r, head)
            for (k, h) in heads.enumerated() {
                let n = CellRef.name(head, a.cols.lowerBound + k), old = row.children.first { $0.attr("r") == n }
                let c = XNode(q + "c", [("r", n)] + (old?.attr("s").map { [("s", $0)] } ?? []) + [("t", "inlineStr")], [XNode(q + "is", [], [XNode(q + "t", [("xml:space", "preserve")], [XNode(text: h)])])])
                if let old, let i = row.children.firstIndex(where: { $0 === old }) { row.children[i] = c }
                else { row.children.insert(c, at: row.children.firstIndex { ($0.attr("r").flatMap(CellRef.parse)?.col ?? 0) > a.cols.lowerBound + k } ?? row.children.count) }
            }
            if !r.attrs.contains(where: { $0.name == "xmlns:r" }) { r.set("xmlns:r", "http://schemas.openxmlformats.org/officeDocument/2006/relationships") }
            let l = r.ensure("tableParts", order: sheetOrder)
            l.children.append(XNode(q + "tablePart", [("r:id", rid)])); l.set("count", String(l.children.count))
            try p.zip.write(part, d.data())
        }
    }
    func dropTable(_ s: Int, part tp: String, cursor: Cursor) throws {
        let part = sheets[s].part
        try restructure(cursor) { p in
            guard let id = p.rels(part).first(where: { $0.value.target == tp })?.key else { return }
            let d = try p.xml(part), r = d.root
            if let l = r.child("tableParts") { l.children = l.elements.filter { $0.prefixedAttr("id") != id }; l.set("count", String(l.children.count)); if l.children.isEmpty { r.put("tableParts", nil, order: sheetOrder) } }
            try p.zip.write(part, d.data())
            try p.removeRel(part, id: id); p.zip.remove(tp); try p.setContentType(tp, nil)
        }
    }
}
