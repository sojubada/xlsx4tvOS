import Foundation

/// 시트 위의 개체(그림·차트·글상자). 자리는 pt 로 다루고, 저장할 때는 칸과 그 안의 거리로 바꾼다.
struct SheetObject: Equatable {
    enum Kind: Equatable { case picture, chart(String), shape, other }
    var index: Int            // drawing 안에서의 순서
    var kind: Kind
    var x = 0.0, y = 0.0, w = 0.0, h = 0.0
    var text = ""
}

extension Workbook {
    private static let xdr = "http://schemas.openxmlformats.org/drawingml/2006/spreadsheetDrawing", am = "http://schemas.openxmlformats.org/drawingml/2006/main"
    private static let emu = 12700.0

    /// 칸 경계(pt, 0 부터). GridView 가 가진 것과 같은 배열.
    struct Axes { let x: [Double], y: [Double]
        func cell(_ v: Double, _ l: [Double]) -> (Int, Double) {
            var lo = 0, hi = max(0, l.count - 2)
            while lo < hi { let m = (lo + hi + 1) / 2; if l[m] <= v { lo = m } else { hi = m - 1 } }
            return (lo, max(0, v - (l.indices.contains(lo) ? l[lo] : 0)))
        }
    }
    private static func mark(_ n: String, _ px: Double, _ py: Double, _ a: Axes) -> XNode {
        let (c, dx) = a.cell(px, a.x), (r, dy) = a.cell(py, a.y)
        func t(_ k: String, _ v: Int) -> XNode { XNode("xdr:" + k, [], [XNode(text: String(v))]) }
        return XNode("xdr:" + n, [], [t("col", c), t("colOff", Int(dx * emu)), t("row", r), t("rowOff", Int(dy * emu))])
    }
    private func drawingPart(_ s: Int, _ p: inout OfficePackage) throws -> String {
        let part = sheets[s].part
        if let g = p.related(part, "drawing") { return g }
        let g = Self.free(p, dir + "drawings/drawing", "xml")
        try p.zip.write(g, XDocument(root: XNode("xdr:wsDr", [("xmlns:xdr", Self.xdr), ("xmlns:a", Self.am)])).data())
        try p.setContentType(g, "application/vnd.openxmlformats-officedocument.drawing+xml")
        let id = try p.addRel(part, type: "drawing", target: g), d = try p.xml(part)
        if !d.root.attrs.contains(where: { $0.name == "xmlns:r" }) { d.root.set("xmlns:r", "http://schemas.openxmlformats.org/officeDocument/2006/relationships") }
        let order = ["legacyDrawing", "legacyDrawingHF", "drawingHF", "picture", "oleObjects", "controls", "webPublishItems", "tableParts", "extLst"]
        d.root.children.insert(XNode(d.root.prefix + "drawing", [("r:id", id)]), at: d.root.children.firstIndex { order.contains($0.local) } ?? d.root.children.count)
        try p.zip.write(part, d.data())
        return g
    }
    private func anchor(_ s: Int, _ box: (x: Double, y: Double, w: Double, h: Double), _ a: Axes, cursor: Cursor, _ make: (inout OfficePackage, String, Int) throws -> XNode) throws {
        try restructure(cursor) { p in
            let g = try drawingPart(s, &p)
            var id = 1; try p.xml(g).root.walk { if $0.local == "cNvPr" { id = max(id, $0.attr("id").flatMap(Int.init) ?? 0) } }
            let body = try make(&p, g, id + 1), d = try p.xml(g), q = d.root.prefix
            func rename(_ n: XNode) -> XNode { n.kind != .element ? n : XNode(n.name.hasPrefix("xdr:") ? q + n.local : n.name, n.attrs.map { ($0.name, $0.value) }, n.children.map(rename)) }
            let an = XNode("xdr:twoCellAnchor", [("editAs", "oneCell")], [Self.mark("from", box.x, box.y, a), Self.mark("to", box.x + box.w, box.y + box.h, a), body, XNode("xdr:clientData")])
            if !d.root.attrs.contains(where: { $0.name == "xmlns:a" }) { d.root.set("xmlns:a", Self.am) }
            d.root.children.append(rename(an))
            try p.zip.write(g, d.data())
        }
    }
    private static func xfrm(_ b: (x: Double, y: Double, w: Double, h: Double), _ q: String = "a:") -> XNode {
        XNode(q + "xfrm", [], [XNode("a:off", [("x", String(Int(b.x * emu))), ("y", String(Int(b.y * emu)))]), XNode("a:ext", [("cx", String(Int(b.w * emu))), ("cy", String(Int(b.h * emu)))])])
    }

    func addPicture(_ s: Int, _ data: Data, ext: String, name: String, _ b: (x: Double, y: Double, w: Double, h: Double), _ a: Axes, cursor: Cursor) throws {
        try anchor(s, b, a, cursor: cursor) { p, g, id in
            let m = Self.free(p, dir + "media/image", ext)
            try p.zip.write(m, data); try p.setDefaultType(ext, ext == "png" ? "image/png" : "image/jpeg")
            let rid = try p.addRel(g, type: "image", target: m)
            return XNode("xdr:pic", [], [XNode("xdr:nvPicPr", [], [XNode("xdr:cNvPr", [("id", String(id)), ("name", "그림 \(id)"), ("descr", name)]), XNode("xdr:cNvPicPr", [], [XNode("a:picLocks", [("noChangeAspect", "1")])])]),
                XNode("xdr:blipFill", [], [XNode("a:blip", [("xmlns:r", "http://schemas.openxmlformats.org/officeDocument/2006/relationships"), ("r:embed", rid)]), XNode("a:stretch", [], [XNode("a:fillRect")])]),
                XNode("xdr:spPr", [], [Self.xfrm(b), XNode("a:prstGeom", [("prst", "rect")], [XNode("a:avLst")])])])
        }
    }
    func addShape(_ s: Int, _ preset: String, text: String, _ b: (x: Double, y: Double, w: Double, h: Double), _ a: Axes, cursor: Cursor) throws {
        let box = preset == "textBox"
        try anchor(s, b, a, cursor: cursor) { _, _, id in
            XNode("xdr:sp", [("macro", ""), ("textlink", "")], [XNode("xdr:nvSpPr", [], [XNode("xdr:cNvPr", [("id", String(id)), ("name", (box ? "글상자 " : "도형 ") + String(id))]), XNode("xdr:cNvSpPr", box ? [("txBox", "1")] : [])]),
                XNode("xdr:spPr", [], [Self.xfrm(b), XNode("a:prstGeom", [("prst", box ? "rect" : preset)], [XNode("a:avLst")]), XNode("a:solidFill", [], [XNode("a:srgbClr", [("val", box ? "FFFFFF" : "4472C4")])]), XNode("a:ln", [("w", "9525")], [XNode("a:solidFill", [], [XNode("a:srgbClr", [("val", box ? "7F7F7F" : "2F528F")])])])]),
                Self.body(text, white: !box)])
        }
    }
    private static func body(_ t: String, white: Bool) -> XNode {
        XNode("xdr:txBody", [], [XNode("a:bodyPr", [("vertOverflow", "clip"), ("wrap", "square"), ("anchor", white ? "ctr" : "t")]), XNode("a:lstStyle")] + t.components(separatedBy: "\n").map { l in
            XNode("a:p", [], [XNode("a:pPr", [("algn", white ? "ctr" : "l")])] + (l.isEmpty ? [] : [XNode("a:r", [], [XNode("a:rPr", [("lang", "ko-KR"), ("sz", "1100")], [XNode("a:solidFill", [], [XNode("a:srgbClr", [("val", white ? "FFFFFF" : "000000")])])]), XNode("a:t", [], [XNode(text: l)])])]))
        })
    }
    func addChart(_ s: Int, _ spec: ChartSpec, _ b: (x: Double, y: Double, w: Double, h: Double), _ a: Axes, cursor: Cursor) throws {
        try anchor(s, b, a, cursor: cursor) { p, g, id in
            let c = Self.free(p, dir + "charts/chart", "xml")
            try p.zip.write(c, spec.xml()); try p.setContentType(c, "application/vnd.openxmlformats-officedocument.drawingml.chart+xml")
            let rid = try p.addRel(g, type: "chart", target: c), zero = XNode("xdr:xfrm", [], [XNode("a:off", [("x", "0"), ("y", "0")]), XNode("a:ext", [("cx", "0"), ("cy", "0")])])
            return XNode("xdr:graphicFrame", [("macro", "")], [XNode("xdr:nvGraphicFramePr", [], [XNode("xdr:cNvPr", [("id", String(id)), ("name", "차트 \(id)")]), XNode("xdr:cNvGraphicFramePr")]), zero,
                XNode("a:graphic", [], [XNode("a:graphicData", [("uri", "http://schemas.openxmlformats.org/drawingml/2006/chart")], [XNode("c:chart", [("xmlns:c", "http://schemas.openxmlformats.org/drawingml/2006/chart"), ("xmlns:r", "http://schemas.openxmlformats.org/officeDocument/2006/relationships"), ("r:id", rid)])])])])
        }
    }

    func objects(_ s: Int, _ a: Axes) -> [SheetObject] {
        guard let g = package.related(sheets[s].part, "drawing"), let d = package.xmlIfPresent(g) else { return [] }
        let rels = package.rels(g)
        func at(_ m: XNode?) -> (Double, Double)? {
            guard let m, let c = m.child("col").flatMap({ Int($0.allText) }), let r = m.child("row").flatMap({ Int($0.allText) }) else { return nil }
            func off(_ k: String) -> Double { (m.child(k).flatMap { Double($0.allText) } ?? 0) / Self.emu }
            return ((a.x.indices.contains(c) ? a.x[c] : a.x.last ?? 0) + off("colOff"), (a.y.indices.contains(r) ? a.y[r] : a.y.last ?? 0) + off("rowOff"))
        }
        return d.root.elements.enumerated().compactMap { i, n in
            guard n.local.hasSuffix("Anchor") else { return nil }
            var o = SheetObject(index: i, kind: .other)
            if n.child("pic") != nil { o.kind = .picture } else if n.child("sp") != nil { o.kind = .shape; var l: [String] = []; n.child("sp")?.child("txBody")?.all("p").forEach { p in l.append(p.all("r").map { $0.child("t")?.allText ?? "" }.joined()) }; o.text = l.joined(separator: "\n") }
            else if let c = n.first(where: { $0.local == "chart" })?.prefixedAttr("id"), let t = rels[c]?.target { o.kind = .chart(t) }
            func ext(_ e: XNode?) -> (Double, Double)? { guard let e, let w = e.attr("cx").flatMap(Double.init), let h = e.attr("cy").flatMap(Double.init) else { return nil }; return (w / Self.emu, h / Self.emu) }
            if let p = n.child("pos"), let e = ext(n.child("ext")) { o.x = (p.attr("x").flatMap(Double.init) ?? 0) / Self.emu; o.y = (p.attr("y").flatMap(Double.init) ?? 0) / Self.emu; (o.w, o.h) = e }
            else if let f = at(n.child("from")) { (o.x, o.y) = f; if let t = at(n.child("to")) { o.w = t.0 - f.0; o.h = t.1 - f.1 } else if let e = ext(n.child("ext")) { (o.w, o.h) = e } }
            return o
        }
    }
    private func object(_ s: Int, _ i: Int, cursor: Cursor, _ f: (XNode, XNode, inout OfficePackage, String) throws -> Void) throws {
        try restructure(cursor) { p in
            guard let g = p.related(sheets[s].part, "drawing") else { return }
            let d = try p.xml(g), l = d.root.elements
            guard l.indices.contains(i) else { return }
            try f(d.root, l[i], &p, g)
            try p.zip.write(g, d.data())
        }
    }
    func placeObject(_ s: Int, _ i: Int, _ b: (x: Double, y: Double, w: Double, h: Double), _ a: Axes, cursor: Cursor) throws {
        try object(s, i, cursor: cursor) { root, n, _, _ in
            let q = root.prefix
            func fix(_ m: XNode) -> XNode { XNode(q + m.local, [], m.children.map { XNode(q + $0.local, [], $0.children) }) }
            let rest = n.elements.filter { !["from", "to", "pos", "ext"].contains($0.local) }
            // 도형 자신이 들고 있는 크기도 맞춘다(엑셀은 앵커를 쓰지만 다른 프로그램은 이것을 본다).
            for o in rest { if let x = o.child("spPr")?.child("xfrm"), let k = o.child("spPr")?.children.firstIndex(where: { $0 === x }) { let y = Self.xfrm(b); y.attrs = x.attrs; o.child("spPr")!.children[k] = y } }
            let m = XNode(q + "twoCellAnchor", [("editAs", "oneCell")], [fix(Self.mark("from", max(0, b.x), max(0, b.y), a)), fix(Self.mark("to", max(0, b.x) + max(4, b.w), max(0, b.y) + max(4, b.h), a))] + rest)
            if let k = root.children.firstIndex(where: { $0 === n }) { root.children[k] = m }
        }
    }
    func removeObject(_ s: Int, _ i: Int, cursor: Cursor) throws {
        try object(s, i, cursor: cursor) { root, n, p, g in
            root.children.removeAll { $0 === n }
            if let c = n.first(where: { $0.local == "chart" })?.prefixedAttr("id"), let r = p.rels(g)[c] { p.zip.remove(r.target); try p.setContentType(r.target, nil); try p.removeRel(g, id: c) }
        }
    }
    func objectText(_ s: Int, _ i: Int, _ t: String, cursor: Cursor) throws {
        try object(s, i, cursor: cursor) { root, n, _, _ in
            guard let sp = n.child("sp") else { return }
            let old = sp.child("txBody"), white = old?.child("bodyPr")?.attr("anchor") == "ctr", b = Self.body(t, white: white)
            let new = XNode(sp.prefix + "txBody", [], [old?.child("bodyPr") ?? b.children[0], old?.child("lstStyle") ?? b.children[1]] + b.all("p"))
            // 첫 글자의 모양을 이어받는다.
            if let look = old?.first(where: { $0.local == "rPr" }), let pp = old?.all("p").first?.child("pPr") { new.walk { r in if r.local == "p" { r.children = r.children.map { $0.local == "pPr" ? pp : $0 } }; if r.local == "r" { r.children = r.children.map { $0.local == "rPr" ? look : $0 } } } }
            if let k = sp.children.firstIndex(where: { $0.local == "txBody" }) { sp.children[k] = new } else { sp.children.append(new) }
        }
    }
    func chart(_ part: String) -> ChartSpec? { (try? package.zip.read(part)).flatMap(ChartSpec.init(xml:)) }
    func setChart(_ part: String, _ spec: ChartSpec, cursor: Cursor) throws { try restructure(cursor) { p in try p.zip.write(part, spec.xml()) } }

    var info: DocInfo { DocInfo.read(package) }
    func setInfo(_ i: DocInfo, cursor: Cursor) throws { try restructure(cursor) { try i.write(&$0) } }
}
