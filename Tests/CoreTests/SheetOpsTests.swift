import XCTest
@testable import OfficeCore

final class SheetOpsTests: XCTestCase {
    let at = (0, 1, 1)
    func blank() throws -> Workbook { try Workbook(data: Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../App/Resources/blank.xlsx"))) }
    func filled(_ l: [String: String]) throws -> Workbook {
        let w = try blank()
        try w.paste(0, l.compactMap { k, v in CellRef.parse(k).map { Workbook.Clip(row: $0.row, col: $0.col, text: v, style: nil) } }, cursor: at)
        return w
    }
    func t(_ w: Workbook, _ a: String, _ s: Int = 0) throws -> String { let p = CellRef.parse(a)!; return try w.editText(s, p.row, p.col) }
    func area(_ s: String) -> Workbook.Area { let b = CellRef.box(s)!; return .init(rows: b.r0...b.r1, cols: b.c0...b.c1) }

    func testMap() {
        var got: [String] = []
        let f = "SUM(A1:$B$2,'시트 1'!C3)+LOG10(D4)&\"A1\"&시트2!$E:$E&2:3+이름+Table1[열 A1]+[1]Sheet1!A1+1.5E3"
        XCTAssertEqual(CellRef.map(f) { s, r in got.append((s.map { $0 + "|" } ?? "") + r.text); return nil }, f)
        XCTAssertEqual(got, ["A1:$B$2", "시트 1|C3", "D4", "시트2|$E:$E", "2:3"])
        XCTAssertEqual(CellRef.map("A1+Old!B2") { s, r in s == "Old" ? ("새 이름", r.text) : nil }, "A1+'새 이름'!B2")
        XCTAssertEqual(CellRef.quoted("AB12"), "'AB12'"); XCTAssertEqual(CellRef.quoted("매출"), "매출")
        XCTAssertEqual(CellRef.slide(list: "A1:B5 C9", row: true, at: 3, by: 2), "A1:B7 C11")
        XCTAssertEqual(CellRef.slide(list: "A3:B5 C4", row: true, at: 3, by: -2), "A3:B3")
    }
    func testSlide() throws {
        let w = try filled(["A1": "10", "A2": "20", "A3": "30", "A4": "=SUM(A1:A3)", "B4": "=A3*2", "C1": "=$A$4"])
        _ = try w.merge(0, area("D1:E2"), center: false, cursor: at)
        _ = try w.addSheet(after: 0, cursor: at)
        try w.paste(1, [.init(row: 1, col: 1, text: "=\(CellRef.quoted(w.sheets[0].name))!A3", style: nil)], cursor: (1, 1, 1))
        w.addMemo(0, 3, 1, "여기", author: "로브")
        try w.slide(0, row: true, at: 2, by: 1, cursor: at)
        XCTAssertEqual(try t(w, "A5"), "=SUM(A1:A4)"); XCTAssertEqual(try t(w, "B5"), "=A4*2"); XCTAssertEqual(try t(w, "C1"), "=$A$5"); XCTAssertEqual(try t(w, "A1", 1), "=\(CellRef.quoted(w.sheets[0].name))!A4")
        XCTAssertEqual(w.merges(0), [area("D1:E3")]); XCTAssertEqual(w.memos(0).map { CellRef.name($0.row, $0.col) }, ["A4"])
        try w.slide(0, row: false, at: 1, by: 1, cursor: at)
        XCTAssertEqual(try t(w, "B5"), "=SUM(B1:B4)"); XCTAssertEqual(try t(w, "D1"), "=$B$5")
        try w.slide(0, row: true, at: 4, by: -1, cursor: at)
        XCTAssertEqual(try t(w, "B4"), "=SUM(B1:B3)"); XCTAssertEqual(try t(w, "C4"), "=#REF!*2"); XCTAssertEqual(w.memos(0).count, 0)
        for _ in 0..<3 { _ = w.undo() }
        XCTAssertEqual(try t(w, "A4"), "=SUM(A1:A3)"); XCTAssertEqual(w.memos(0).map { CellRef.name($0.row, $0.col) }, ["A3"])
        for _ in 0..<2 { _ = w.redo() }
        XCTAssertEqual(try t(w, "B5"), "=SUM(B1:B4)"); XCTAssertEqual(w.memos(0).map { CellRef.name($0.row, $0.col) }, ["B4"])
    }
    func testSheets() throws {
        let w = try filled(["A1": "5"]), n0 = w.sheets[0].name
        let i = try w.addSheet(after: 0, cursor: at)
        try w.paste(i, [.init(row: 1, col: 1, text: "=\(CellRef.quoted(n0))!A1+1", style: nil)], cursor: at)
        try w.renameSheet(0, "새 이름", cursor: at); XCTAssertEqual(try t(w, "A1", 1), "='새 이름'!A1+1")
        XCTAssertThrowsError(try w.renameSheet(1, "새 이름", cursor: at)); XCTAssertThrowsError(try w.renameSheet(1, "a/b", cursor: at))
        try w.moveSheet(1, to: 0, cursor: at); XCTAssertEqual(w.sheets.map(\.name)[1], "새 이름")
        let d = try w.duplicateSheet(1, cursor: at); XCTAssertEqual(w.sheets[d].name, "새 이름 (2)"); XCTAssertEqual(try t(w, "A1", d), "5")
        try w.deleteSheet(1, cursor: at); XCTAssertEqual(try t(w, "A1"), "=#REF!+1"); XCTAssertEqual(w.sheets.count, 2)
        try w.hideSheet(1, true, cursor: at); XCTAssertThrowsError(try w.deleteSheet(0, cursor: at))
        // 서식을 만든 뒤 통째로 되돌렸다 다시 해도 서식 번호가 맞아야 한다.
        try w.format(0, rows: 1...1, cols: 1...1, CellPatch(bold: true), cursor: at)
        _ = w.undo(); _ = w.undo(); _ = w.redo(); _ = w.redo(); XCTAssertTrue(w.look(0, 1, 1).bold)
    }
    func testDataTools() throws {
        let w = try filled(["A1": "이름", "B1": "값", "A2": "다", "B2": "3", "A3": "가", "B3": "=B2*2", "A4": "나", "B4": "1", "A5": "가", "B5": "9"])
        let key: (Int, Int) -> CellKey = { r, c in
            let s = (try? w.editText(0, r, c)) ?? ""; if s.isEmpty { return .blank }; return Double(s).map(CellKey.number) ?? .text(s)
        }
        XCTAssertTrue(w.looksLikeHeader(0, area("A1:B5"), key))
        try w.sort(0, area("A1:B5"), by: [(1, false), (2, true)], header: true, key, cursor: at)
        XCTAssertEqual(try (1...5).map { try t(w, "A\($0)") }, ["이름", "가", "가", "나", "다"]); XCTAssertEqual(try t(w, "B2"), "=B1*2")
        _ = w.undo(); XCTAssertEqual(try t(w, "A2"), "다")
        XCTAssertEqual(try w.dedupe(0, area("A1:A5"), header: true, { (try? w.editText(0, $0, $1)) ?? "" }, cursor: at), 1); XCTAssertEqual(try t(w, "A5"), "")
        try w.paste(0, [("D1", "1월"), ("E1", "2026-12-30"), ("F1", "2"), ("F2", "4"), ("G1", "월"), ("H1", "a,b,\"c,d\"")].map { a, v in let p = CellRef.parse(a)!; return .init(row: p.row, col: p.col, text: v, style: nil) }, cursor: at)
        try w.fillSeries(0, area("D1:G14"), down: true, cursor: at)
        XCTAssertEqual(try ["D13", "E3", "F3", "F14", "G8"].map { try t(w, $0) }, ["1월", "2027-01-01", "6", "28", "월"])
        XCTAssertEqual(try w.splitText(0, rows: 1...1, col: 8, by: ",", cursor: at), 3); XCTAssertEqual(try t(w, "J1"), "c,d")
        XCTAssertEqual(try w.replaceAll([0], "월", "달", in: area("D1:D2"), matchCase: false, cursor: at), 2); XCTAssertEqual(try t(w, "D2"), "2달")
        XCTAssertEqual(Csv.parse("a,\"b\"\"c\n\",\r\n1,2", ","), [["a", "b\"c\n", ""], ["1", "2"]])
    }
    /// 바깥 프로그램으로 열어 볼 파일.
    func testEverything() throws {
        let w = try filled(["A1": "품목", "B1": "수량", "C1": "금액", "A2": "가", "B2": "3", "C2": "300", "A3": "나", "B3": "5", "C3": "150", "A4": "다", "B4": "2", "C4": "900", "E1": "https", "A8": "글 줄바꿈"])
        try w.format(0, rows: 1...1, cols: 1...3, CellPatch(bold: true, size: 14, font: "맑은 고딕", strike: true, vertical: "center", wrap: true, edges: .init(sides: ["bottom"], style: "double", color: 0xFF0000)), cursor: at)
        try w.format(0, rows: 2...4, cols: 3...3, CellPatch(format: .code("#,##0\"원\""), indentBy: 1, rotation: 45), cursor: at)
        let i = try w.addSheet(after: 0, cursor: at)
        try w.tabColor(i, 0x00AA00, cursor: at); try w.freeze(0, row: 2, col: 2, cursor: at); try w.setViewFlag(0, "showGridLines", false, cursor: at)
        try w.rowHeight(0, 8...9, 40, cursor: at); try w.colWidth(0, 1...2, 20, cursor: at); try w.hide(0, rows: 12...13, true, cursor: at); try w.outline(0, rows: 2...3, 1, cursor: at)
        try w.setLink(0, 1, 5, "https://example.com/?a=1&b=2", cursor: at); try w.validate(0, area("B2:B4"), range: (0, 100), cursor: at); try w.validate(0, area("F1:F3"), list: "예, 아니오", cursor: at)
        for c in [Workbook.Cond.bar(0x638EC6), .scale([0xF8696B, 0xFFEB84, 0x63BE7B]), .compare("greaterThan", "2"), .contains("가"), .duplicate, .top(2, bottom: false), .icons("3Arrows"), .average(above: true)] { try w.addCondition(0, area("B2:B4"), c, color: (0x9C0006, 0xFFC7CE), cursor: at) }
        try w.define("단가", "\(CellRef.quoted(w.sheets[0].name))!$C$2:$C$4", cursor: at); try w.printName(0, area: true, "$A$1:$C$4", cursor: at); try w.printName(0, area: false, "$1:$1", cursor: at)
        try w.margins(0, ["left": "0.5"], cursor: at); _ = try w.pageBreak(0, row: 4, cursor: at); try w.setHeaderFooter(0, header: "&C머리글", footer: "&C&P / &N", cursor: at); try w.pageSetup(0, ["orientation": "landscape", "paperSize": "9"], fit: true, cursor: at)
        try w.makeTable(0, area("A1:C4"), style: "TableStyleMedium2", cursor: at); XCTAssertEqual(w.table(at: 2, 2, sheet: 0)?.name, "표1")
        let ax = Workbook.Axes(x: (0...30).map { Double($0) * 54 }, y: (0...60).map { Double($0) * 15 })
        var spec = ChartSpec(); spec.title = "금액"; spec.categories = ["가", "나", "다"]; spec.categoryRef = "\(CellRef.quoted(w.sheets[0].name))!$A$2:$A$4"; spec.series = [.init(name: "금액", nameRef: "\(CellRef.quoted(w.sheets[0].name))!$C$1", values: [300, 150, 900], ref: "\(CellRef.quoted(w.sheets[0].name))!$C$2:$C$4")]; spec.labels = true
        for (k, kind) in ChartSpec.Kind.allCases.enumerated() { spec.kind = kind; try w.addChart(0, spec, (x: 300 + Double(k % 3) * 260, y: 100 + Double(k / 3) * 180, w: 250, h: 170), ax, cursor: at) }
        try w.addPicture(0, Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!, ext: "png", name: "점", (x: 10, y: 200, w: 60, h: 60), ax, cursor: at)
        try w.addShape(0, "textBox", text: "글상자\n둘째 줄", (x: 10, y: 300, w: 120, h: 50), ax, cursor: at); try w.addShape(0, "ellipse", text: "원", (x: 150, y: 300, w: 80, h: 50), ax, cursor: at)
        var o = w.objects(0, ax); XCTAssertEqual(o.count, 11); XCTAssertEqual(o[9].text, "글상자\n둘째 줄"); XCTAssertEqual(o[0].w, 250, accuracy: 0.1)
        if case .chart(let p) = o[0].kind { XCTAssertEqual(w.chart(p)?.series, spec.series.map { $0 }); XCTAssertEqual(w.chart(p)?.kind, .column) } else { XCTFail() }
        try w.placeObject(0, 10, (x: 160, y: 310, w: 90, h: 60), ax, cursor: at); try w.objectText(0, 9, "고친 글", cursor: at); try w.removeObject(0, 7, cursor: at); o = w.objects(0, ax); XCTAssertEqual(o.count, 10); XCTAssertEqual(o[8].text, "고친 글"); XCTAssertEqual(o[9].x, 160, accuracy: 0.1)
        try w.slide(0, row: true, at: 3, by: 1, cursor: at); try w.slide(0, row: false, at: 2, by: 1, cursor: at)
        XCTAssertEqual(w.names.first?.text, "\(CellRef.quoted(w.sheets[0].name))!$D$2:$D$5"); XCTAssertEqual(w.table(at: 2, 2, sheet: 0)?.area, area("A1:D5"))
        w.addMemo(0, 2, 1, "메모", author: "로브"); _ = try w.duplicateSheet(0, cursor: at)
        try w.setFilter(i, area("A1:B3"), cursor: at); try w.applyFilter(i, col: 1, .values(["가", ""]), shows: { $0 != 3 }, cursor: at); XCTAssertEqual(w.filterRules(i), [1: .values(["가", ""])])
        try w.protect(i, true, cursor: at)
        var info = w.info; info.values["title"] = "시험 문서"; try w.setInfo(info, cursor: at)
        let d = try w.serialized(); XCTAssertEqual(try Workbook(data: d).info.values["title"], "시험 문서")
        if let p = ProcessInfo.processInfo.environment["SHEET_OUT"] { try d.write(to: URL(fileURLWithPath: p)) }
        _ = try Workbook.digest(d)
        while w.undo() != nil {}; XCTAssertEqual(try t(w, "A1"), ""); XCTAssertEqual(w.sheets.count, 1)
        while w.redo() != nil {}; XCTAssertEqual(try Workbook.digest(w.serialized()), try Workbook.digest(d))
    }
}

final class SheetTemplateTests: XCTestCase {
    func testTemplatesAndHeader() throws {
        let blank = try Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../App/Resources/blank.xlsx"))
        for (n, make) in SheetTemplates.list {
            let d = try make(blank), w = try Workbook(data: d)
            XCTAssertEqual(w.sheets.count, 1, n); XCTAssertNotNil(w.printSetup(0).titleRows, n)
            if let o = ProcessInfo.processInfo.environment["TEMPLATE_OUT"] { try d.write(to: URL(fileURLWithPath: "\(o)/\(n).xlsx")) }
        }
        let p = HeaderFooter.parts("&L&\"맑은 고딕,굵게\"&12&A&C&P / &N&R&&끝", page: 2, of: 5, sheet: "표", file: "x")
        XCTAssertEqual(p.left, "표"); XCTAssertEqual(p.center, "2 / 5"); XCTAssertEqual(p.right, "&끝")
    }
}
