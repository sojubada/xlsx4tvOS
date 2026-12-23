import Foundation

/// 한 칸의 메모. 엑셀에는 두 가지가 있다.
///  - 대화형 메모(threadedComment): 작성자·답글·해결이 있다. 옛 엑셀이 읽을 수 있게 같은 내용을 노트로도 적는다(엑셀이 하는 그대로).
///  - 노트(comments.xml): 글상자 하나. 작성자는 있지만 답글은 없다.
struct CellMemo {
    struct Item { var id: String; var author: String; var date: String; var text: String; var node: XNode? }
    var row: Int, col: Int
    var threaded: Bool
    var items: [Item]
    var done = false
    /// 노트의 원문(글자 서식까지). 고치지 않았으면 그대로 쓴다.
    var note: XNode?
}

extension Workbook {
    fileprivate static let tc = "http://schemas.microsoft.com/office/spreadsheetml/2018/threadedcomments"
    fileprivate static let relThread = "http://schemas.microsoft.com/office/2017/10/relationships/threadedComment"
    fileprivate static let relPerson = "http://schemas.microsoft.com/office/2017/10/relationships/person"
    fileprivate static let xr = "http://schemas.microsoft.com/office/spreadsheetml/2014/revision"

    fileprivate func people() -> [String: String] {
        var out: [String: String] = [:]
        if let p = package.related(mainPart, "person"), let d = package.xmlIfPresent(p) { for x in d.root.all("person") { if let id = x.attr("id") { out[id] = x.attr("displayName") ?? "" } } }
        return out
    }
    func readMemos(_ s: Int) -> [CellMemo] {
        let part = sheets[s].part
        guard !part.isEmpty else { return [] }
        var out: [CellMemo] = []
        var threads = Set<String>()
        if let p = package.related(part, "threadedComment"), let d = package.xmlIfPresent(p) {
            let who = people()
            var at: [String: Int] = [:]
            for c in d.root.all("threadedComment") {
                let it = CellMemo.Item(id: c.attr("id") ?? "", author: c.attr("personId").flatMap { who[$0] } ?? "", date: c.attr("dT") ?? "", text: c.child("text")?.allText ?? "", node: c)
                if let q = c.attr("parentId"), let k = at[q] { out[k].items.append(it); at[it.id] = k; continue }
                guard let r = c.attr("ref").flatMap(CellRef.parse) else { continue }
                at[it.id] = out.count; threads.insert(CellRef.name(r.row, r.col))
                out.append(CellMemo(row: r.row, col: r.col, threaded: true, items: [it], done: ["1", "true"].contains(c.attr("done") ?? "")))
            }
        }
        if let p = package.related(part, "comments"), let d = package.xmlIfPresent(p) {
            let who = d.root.child("authors")?.all("author").map(\.allText) ?? []
            for c in d.root.child("commentList")?.all("comment") ?? [] {
                guard let r = c.attr("ref").flatMap(CellRef.parse), !threads.contains(CellRef.name(r.row, r.col)) else { continue }
                let k = c.attr("authorId").flatMap(Int.init) ?? -1, a = who.indices.contains(k) ? who[k] : ""
                var t = c.child("text").map { n in n.children.map { $0.local == "t" ? $0.allText : $0.local == "r" ? ($0.child("t")?.allText ?? "") : "" }.joined() } ?? ""
                // 엑셀은 노트 첫 줄에 "이름:" 을 넣는다. 작성자로 따로 보여 주므로 떼어 낸다.
                if !a.isEmpty, t.hasPrefix(a + ":") { t = String(t.dropFirst(a.count + 1)).trimmingCharacters(in: .newlines) }
                out.append(CellMemo(row: r.row, col: r.col, threaded: false, items: [.init(id: "note:" + CellRef.name(r.row, r.col), author: a.hasPrefix("tc=") ? "" : a, date: "", text: t, node: nil)], note: c))
            }
        }
        return out.sorted { ($0.row, $0.col) < ($1.row, $1.col) }
    }

    /// 한 시트의 메모 부분들을 새로 적는다.
    func writeMemos(_ l: [CellMemo], sheet s: Int, into out: inout OfficePackage, sheetRoot root: XNode) throws {
        let part = sheets[s].part
        func dir(_ d: String) -> String { let up = (mainPart as NSString).deletingLastPathComponent; return up.isEmpty ? d : up + "/" + d }
        func free(_ stem: String, _ ext: String) -> String { var n = 1; while out.zip.contains("\(stem)\(n).\(ext)") { n += 1 }; return "\(stem)\(n).\(ext)" }
        func drop(_ type: String) throws {
            for (id, r) in out.rels(part) where r.type == type { out.zip.remove(r.target); try out.removeRel(part, id: id); try out.setContentType(r.target, nil) }
        }
        let l = l.sorted { ($0.row, $0.col) < ($1.row, $1.col) }

        // 1) 작성자 명단
        let threads = l.filter(\.threaded)
        var ids: [String: String] = [:]
        if !threads.isEmpty {
            let p = out.related(mainPart, "person") ?? dir("persons/person.xml")
            var d = out.xmlIfPresent(p) ?? XDocument(root: XNode("personList", [("xmlns", Self.tc), ("xmlns:x", "http://schemas.openxmlformats.org/spreadsheetml/2006/main")]))
            for x in d.root.all("person") { if let id = x.attr("id"), let n = x.attr("displayName"), ids[n] == nil { ids[n] = id } }
            var kids = d.root.children
            for a in threads.flatMap({ $0.items }).map(\.author) where ids[a] == nil {
                let g = MemoText.guid(); ids[a] = g
                kids.append(XNode(d.root.prefix + "person", [("displayName", a), ("id", g), ("userId", a), ("providerId", "None")]))
            }
            d.root = d.root.with(children: kids)
            try out.zip.write(p, d.data())
            if out.related(mainPart, "person") == nil { try out.addRel(mainPart, type: Self.relPerson, target: p) }
            try out.setContentType(p, "application/vnd.ms-excel.person+xml")
        }
        // 2) 대화형 메모
        if threads.isEmpty { try drop("threadedComment") } else {
            let p = out.related(part, "threadedComment") ?? free(dir("threadedComments/threadedComment"), "xml")
            let old = out.xmlIfPresent(p)?.root ?? XNode("ThreadedComments", [("xmlns", Self.tc), ("xmlns:x", "http://schemas.openxmlformats.org/spreadsheetml/2006/main")])
            var kids: [XNode] = []
            for t in threads { for (k, i) in t.items.enumerated() {
                let n: XNode
                if let o = i.node { n = o.copy() } else {
                    n = XNode(old.prefix + "threadedComment", [("ref", CellRef.name(t.row, t.col)), ("dT", i.date), ("personId", ids[i.author] ?? ""), ("id", i.id)], [XNode(old.prefix + "text", [], [XNode(text: i.text)])])
                    if k > 0 { n.set("parentId", t.items[0].id) }
                }
                if k == 0 { n.set("done", t.done ? "1" : n.attr("done") == nil ? nil : "0") }
                kids.append(n)
            } }
            try out.zip.write(p, XDocument(root: old.with(children: kids)).data())
            if out.related(part, "threadedComment") == nil { try out.addRel(part, type: Self.relThread, target: p) }
            try out.setContentType(p, "application/vnd.ms-excel.threadedcomments+xml")
        }
        // 3) 노트(대화형 메모의 사본 포함)
        let vmlRef = root.child("legacyDrawing")?.prefixedAttr("id").flatMap { out.rels(part)[$0]?.target }
        if l.isEmpty { try drop("comments") } else {
            let p = out.related(part, "comments") ?? free(dir("comments"), "xml")
            let old = out.xmlIfPresent(p)?.root ?? XNode("comments", [("xmlns", "http://schemas.openxmlformats.org/spreadsheetml/2006/main")])
            let q = old.prefix
            var authors = old.child("authors")?.all("author").map(\.allText) ?? []
            func author(_ a: String) -> String { if let k = authors.firstIndex(of: a) { return String(k) }; authors.append(a); return String(authors.count - 1) }
            let top = XNode(old.name, old.attrs.map { ($0.name, $0.value) })
            if !threads.isEmpty {
                top.set("xmlns:mc", "http://schemas.openxmlformats.org/markup-compatibility/2006"); top.set("xmlns:xr", Self.xr)
                let ig = top.attrs.first { $0.name == "mc:Ignorable" }?.value ?? ""
                if !ig.split(separator: " ").contains("xr") { top.set("mc:Ignorable", ig.isEmpty ? "xr" : ig + " xr") }
            }
            let list = l.map { m -> XNode in
                if !m.threaded, let n = m.note { return n }
                let ref = CellRef.name(m.row, m.col)
                func t(_ s: String) -> XNode { XNode(q + "text", [], [XNode(q + "t", [("xml:space", "preserve")], [XNode(text: s)])]) }
                if m.threaded {
                    let body = "[메모 대화] 새 엑셀에서는 답글까지 이어지는 메모로 보입니다.\n\n" + m.items.enumerated().map { ($0 == 0 ? "" : "답글 — ") + $1.author + ":\n" + $1.text }.joined(separator: "\n\n")
                    return XNode(q + "comment", [("ref", ref), ("authorId", author("tc=" + m.items[0].id)), ("shapeId", "0"), ("xr:uid", m.items[0].id)], [t(body)])
                }
                let a = m.items[0].author
                return XNode(q + "comment", [("ref", ref), ("authorId", author(a)), ("shapeId", "0")], [t((a.isEmpty ? "" : a + ":\n") + m.items[0].text)])
            }
            let rest = old.children.filter { !["authors", "commentList"].contains($0.local) }
            try out.zip.write(p, XDocument(root: top.with(children: [XNode(q + "authors", [], authors.map { XNode(q + "author", [], [XNode(text: $0)]) }), XNode(q + "commentList", [], list)] + rest)).data())
            if out.related(part, "comments") == nil { try out.addRel(part, type: "comments", target: p) }
            try out.setContentType(p, "application/vnd.openxmlformats-officedocument.spreadsheetml.comments+xml")
        }
        // 4) 노트 상자 그림(VML). 이것이 없으면 엑셀은 메모를 보여 주지 않는다.
        var vml = vmlRef.flatMap { try? out.zip.read($0) }.map { String(decoding: $0, as: UTF8.self) } ?? ""
        if vmlRef == nil && l.isEmpty { return }
        if vml.isEmpty {
            vml = "<xml xmlns:v=\"urn:schemas-microsoft-com:vml\" xmlns:o=\"urn:schemas-microsoft-com:office:office\" xmlns:x=\"urn:schemas-microsoft-com:office:excel\"><o:shapelayout v:ext=\"edit\"><o:idmap v:ext=\"edit\" data=\"\(s + 1)\"/></o:shapelayout></xml>"
        }
        var have = Set<String>()
        let want = Set(l.map { CellRef.name($0.row, $0.col) })
        for b in Self.vmlShapes(vml).reversed() {
            guard let ref = b.ref else { continue }
            if want.contains(ref), !have.contains(ref) { have.insert(ref) } else { vml.removeSubrange(b.range) }
        }
        if let end = vml.range(of: "</xml>", options: .backwards) {
            var add = have.count == want.count || vml.contains("_x0000_t202\"") ? "" : "<v:shapetype id=\"_x0000_t202\" coordsize=\"21600,21600\" o:spt=\"202\" path=\"m,l,21600r21600,l21600,xe\"><v:stroke joinstyle=\"miter\"/><v:path gradientshapeok=\"t\" o:connecttype=\"rect\"/></v:shapetype>"
            var n = (Self.numbers(in: vml, after: "_x0000_s").max() ?? (s + 1) * 1024) + 1
            for m in l where !have.contains(CellRef.name(m.row, m.col)) {
                let c = m.col, r = m.row - 1
                add += "<v:shape id=\"_x0000_s\(n)\" type=\"#_x0000_t202\" style=\"position:absolute;margin-left:80pt;margin-top:5pt;width:180pt;height:90pt;z-index:\(n % 1000);visibility:hidden\" fillcolor=\"#ffffe1\" o:insetmode=\"auto\"><v:fill color2=\"#ffffe1\"/><v:shadow on=\"t\" color=\"black\" obscured=\"t\"/><v:path o:connecttype=\"none\"/><v:textbox style=\"mso-direction-alt:auto\"><div style=\"text-align:left\"></div></v:textbox><x:ClientData ObjectType=\"Note\"><x:MoveWithCells/><x:SizeWithCells/><x:Anchor>\(c), 15, \(max(0, r - 1)), 10, \(c + 3), 15, \(max(0, r - 1) + 5), 4</x:Anchor><x:AutoFill>False</x:AutoFill><x:Row>\(r)</x:Row><x:Column>\(m.col - 1)</x:Column></x:ClientData></v:shape>"
                n += 1
            }
            vml.insert(contentsOf: add, at: end.lowerBound)
        }
        let target = vmlRef ?? free(dir("drawings/vmlDrawing"), "vml")
        try out.zip.write(target, Data(vml.utf8))
        try out.setDefaultType("vml", "application/vnd.openxmlformats-officedocument.vmlDrawing")
        if vmlRef == nil {
            let rid = try out.addRel(part, type: "vmlDrawing", target: target)
            let R = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
            var pre = root.attrs.first { $0.value == R && $0.name.hasPrefix("xmlns:") }.map { String($0.name.dropFirst(6)) }
            if pre == nil { root.set("xmlns:r", R); pre = "r" }
            let after = ["legacyDrawingHF", "drawingHF", "picture", "oleObjects", "controls", "webPublishItems", "tableParts", "extLst"]
            root.children.insert(XNode(root.prefix + "legacyDrawing", [(pre! + ":id", rid)]), at: root.children.firstIndex { after.contains($0.local) } ?? root.children.count)
        }
    }
    /// 노트 상자들의 원문 자리와 그 칸.
    private static func vmlShapes(_ s: String) -> [(range: Range<String.Index>, ref: String?)] {
        var out: [(Range<String.Index>, String?)] = []
        var at = s.startIndex
        while let a = s.range(of: "<v:shape ", range: at..<s.endIndex), let b = s.range(of: "</v:shape>", range: a.upperBound..<s.endIndex) {
            let t = String(s[a.lowerBound..<b.upperBound])
            func num(_ n: String) -> Int? {
                guard let x = t.range(of: "<x:\(n)>"), let y = t.range(of: "</x:\(n)>", range: x.upperBound..<t.endIndex) else { return nil }
                return Int(t[x.upperBound..<y.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines))
            }
            var ref: String?
            if t.contains("ObjectType=\"Note\""), let r = num("Row"), let c = num("Column") { ref = CellRef.name(r + 1, c + 1) }
            out.append((a.lowerBound..<b.upperBound, ref)); at = b.upperBound
        }
        return out
    }
    private static func numbers(in s: String, after key: String) -> [Int] {
        s.components(separatedBy: key).dropFirst().compactMap { Int($0.prefix { $0.isNumber }) }
    }

    // MARK: 명령

    func memoThreads() -> [MemoThread] {
        sheets.indices.filter { !sheets[$0].hidden }.flatMap { s in memos(s).map { m in thread(s, m) } }
    }
    func thread(_ s: Int, _ m: CellMemo) -> MemoThread {
        let n = CellRef.name(m.row, m.col)
        return MemoThread(id: "\(s)!\(n)", place: sheets.filter { !$0.hidden }.count > 1 ? "\(sheets[s].name) · \(n)" : n, quote: "",
                          items: m.items.map { MemoItem(id: $0.id, author: $0.author, date: MemoDate.parse($0.date, local: false), text: $0.text) }, done: m.done, canResolve: m.threaded)
    }
    func memo(_ s: Int, _ row: Int, _ col: Int) -> CellMemo? { memos(s).first { $0.row == row && $0.col == col } }
    static func spot(_ id: String) -> (sheet: Int, row: Int, col: Int)? {
        let p = id.components(separatedBy: "!")
        guard p.count == 2, let s = Int(p[0]), let r = CellRef.parse(p[1]) else { return nil }
        return (s, r.row, r.col)
    }
    private func item(_ text: String, _ author: String) -> CellMemo.Item {
        .init(id: MemoText.guid(), author: author, date: MemoDate.text(Date(), local: false, suffix: ".00"), text: TextEditorModel.cleanMultiline(text), node: nil)
    }
    /// 새 메모. 이미 있는 칸이면 답글이 된다.
    func addMemo(_ s: Int, _ row: Int, _ col: Int, _ text: String, author: String) {
        var l = memos(s)
        guard let k = l.firstIndex(where: { $0.row == row && $0.col == col }) else {
            l.append(CellMemo(row: row, col: col, threaded: true, items: [item(text, author)])); setMemos(s, l, at: (s, row, col)); return
        }
        if !l[k].threaded {
            // 노트에 답글을 달면 엑셀의 '메모로 변환'처럼 대화형으로 바뀐다. 첫 마디는 노트의 글 그대로.
            var first = l[k].items[0]
            first.id = MemoText.guid(); first.date = MemoDate.text(Date(), local: false, suffix: ".00"); if first.author.isEmpty { first.author = "노트" }
            l[k] = CellMemo(row: row, col: col, threaded: true, items: [first])
        }
        l[k].items.append(item(text, author)); l[k].done = false
        setMemos(s, l, at: (s, row, col))
    }
    func editMemo(_ s: Int, _ row: Int, _ col: Int, _ id: String, _ text: String) {
        var l = memos(s)
        guard let k = l.firstIndex(where: { $0.row == row && $0.col == col }), let j = l[k].items.firstIndex(where: { $0.id == id }) else { return }
        l[k].items[j].text = TextEditorModel.cleanMultiline(text); l[k].items[j].node = nil; l[k].note = nil
        setMemos(s, l, at: (s, row, col))
    }
    func resolveMemo(_ s: Int, _ row: Int, _ col: Int, _ on: Bool) {
        var l = memos(s)
        guard let k = l.firstIndex(where: { $0.row == row && $0.col == col }), l[k].threaded else { return }
        l[k].done = on; setMemos(s, l, at: (s, row, col))
    }
    /// 첫 마디를 지우면 줄기째 지운다.
    func deleteMemo(_ s: Int, _ row: Int, _ col: Int, _ id: String) {
        var l = memos(s)
        guard let k = l.firstIndex(where: { $0.row == row && $0.col == col }), let j = l[k].items.firstIndex(where: { $0.id == id }) else { return }
        if j == 0 { l.remove(at: k) } else { l[k].items.remove(at: j) }
        setMemos(s, l, at: (s, row, col))
    }
}
