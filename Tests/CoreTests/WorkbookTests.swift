import XCTest
@testable import OfficeCore

let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("fixtures")
func out(_ n: String, _ d: Data) throws {
    guard let dir = ProcessInfo.processInfo.environment["OFFICE_OUT"] else { return }
    try d.write(to: URL(fileURLWithPath: dir).appendingPathComponent(n))
}

final class WorkbookTests: XCTestCase {
    func open() throws -> Workbook { try Workbook(data: Data(contentsOf: fixtures.appendingPathComponent("1-sample.xlsx"))) }

    func testShift() {
        XCTAssertEqual(CellRef.shift("SUM(A1:$B$2)+C3", dr: 1, dc: 1), "SUM(B2:$B$2)+D4")
        XCTAssertEqual(CellRef.shift("LOG10(A1)&\"A1\"&'A1 시트'!B2", dr: 2, dc: 0), "LOG10(A3)&\"A1\"&'A1 시트'!B4")
        XCTAssertEqual(CellRef.shift("A1", dr: -1, dc: 0), "#REF!")
        XCTAssertEqual(CellRef.shift("예산!E5*2", dr: 0, dc: 1), "예산!F5*2")
        XCTAssertEqual(CellRef.shift("TAX2024x+A$1", dr: 3, dc: 1), "TAX2024x+B$1")
        XCTAssertEqual(CellRef.letters(703), "AAA"); XCTAssertEqual(CellRef.parse("XFD1048576")?.col, 16384); XCTAssertNil(CellRef.parse("ZZZ1"))
    }
    func testInterpret() {
        XCTAssertEqual(Workbook.interpret("1,234"), .number(1234, .comma)); XCTAssertEqual(Workbook.interpret("50%"), .number(0.5, .percent))
        XCTAssertEqual(Workbook.interpret("2026-12-23"), .number(46379, .date)); XCTAssertEqual(Workbook.interpret("2026-02-30"), .text("2026-02-30"))
        XCTAssertEqual(Workbook.interpret("'001"), .text("001")); XCTAssertEqual(Workbook.interpret("=A1+1"), .formula("A1+1"))
        XCTAssertEqual(Workbook.interpret("1.2.3"), .text("1.2.3")); XCTAssertEqual(Workbook.interpret("₩5000"), .number(5000, .won))
        XCTAssertEqual(Workbook.interpret("nan"), .text("nan")); XCTAssertEqual(Workbook.interpret("-3.5e2"), .number(-350, nil))
        XCTAssertEqual(Workbook.dateText(46379, date1904: false), "2026-12-23"); XCTAssertEqual(Workbook.dateText(1, date1904: false), "1900-01-01")
    }
    func testEditUndoSave() throws {
        let w = try open(), c = (0, 1, 1)
        XCTAssertEqual(try w.editText(0, 2, 5), "=SUM(B2:D2)"); XCTAssertEqual(try w.editText(0, 1, 1), "항목")
        try w.set(0, [(2, 2, "9999"), (12, 7, "새 글 <&>"), (13, 1, "=B2*2"), (14, 1, "2026-12-23"), (15, 1, "12.5%")], cursor: c)
        XCTAssertEqual(try w.editText(0, 2, 2), "9999"); XCTAssertEqual(try w.editText(0, 12, 7), "새 글 <&>")
        XCTAssertEqual(try w.editText(0, 14, 1), "2026-12-23"); XCTAssertEqual(try w.editText(0, 15, 1), "12.5%")
        try w.format(0, rows: 2...3, cols: 1...2, CellPatch(bold: true, color: .some(0xC02020), fill: .some(0xFFF2CC), align: "center", border: true), cursor: c)
        XCTAssertTrue(w.look(0, 2, 1).bold)
        try w.format(0, rows: 2...2, cols: 2...2, CellPatch(format: .moreDecimals), cursor: c)
        try w.setWidth(0, 2, 20, cursor: c)
        let d = try w.serialized { _, r, col in r == 13 && col == 1 ? .number(19998) : nil }
        try out("edited.xlsx", d)
        XCTAssertEqual(try Workbook.digest(d), try Workbook.digest(w.serialized()))
        for _ in 0..<4 { XCTAssertNotNil(w.undo()) }
        XCTAssertNil(w.undo()); XCTAssertFalse(w.isDirty); XCTAssertEqual(try w.editText(0, 2, 2), "1200"); XCTAssertFalse(w.look(0, 2, 1).bold)
        for _ in 0..<4 { XCTAssertNotNil(w.redo()) }
        XCTAssertEqual(try w.editText(0, 2, 2), "9999"); XCTAssertEqual(try Workbook.digest(w.serialized()), try Workbook.digest(d))
    }
    func testSharedFormula() throws {
        var p = try OfficePackage(data: Data(contentsOf: fixtures.appendingPathComponent("1-sample.xlsx")))
        let part = "xl/worksheets/sheet1.xml"
        var s = String(decoding: try p.zip.read(part), as: UTF8.self)
        s = s.replacingOccurrences(of: "<f>SUM(B2:D2)</f>", with: "<f t=\"shared\" ref=\"E2:E4\" si=\"0\">SUM(B2:D2)</f>")
            .replacingOccurrences(of: "<f>SUM(B3:D3)</f>", with: "<f t=\"shared\" si=\"0\"/>")
        try p.zip.write(part, Data(s.utf8))
        let w = try Workbook(data: p.zip.serialized())
        XCTAssertEqual(try w.editText(0, 3, 5), "=SUM(B3:D3)")
        try w.set(0, [(2, 5, "7")], cursor: (0, 2, 5))
        XCTAssertEqual(try w.editText(0, 3, 5), "=SUM(B3:D3)"); XCTAssertEqual(try w.editText(0, 2, 5), "7")
        _ = w.undo(); XCTAssertEqual(try w.editText(0, 2, 5), "=SUM(B2:D2)")
    }

    func testMemos() throws {
        // 노트가 이미 있는 파일(openpyxl 이 만든 것)에서 시작한다.
        for f in ["1-sample.xlsx", "3-memo.xlsx"] {
            let w = try Workbook(data: Data(contentsOf: fixtures.appendingPathComponent(f))), notes = w.memos(0).count
            XCTAssertEqual(notes, f == "3-memo.xlsx" ? 2 : 0)
            let before = try Workbook.digest(w.serialized())
            w.addMemo(0, 2, 2, "이 숫자 근거가 무엇입니까?\n둘째 줄 <&>", author: "홍길동")
            w.addMemo(0, 2, 2, "견적서 3쪽입니다", author: "김")
            w.addMemo(0, 5, 5, "합계 확인", author: "홍길동"); w.resolveMemo(0, 5, 5, true)
            w.addMemo(1, 1, 1, "둘째 시트 메모", author: "김")
            if notes > 0 {
                XCTAssertEqual(w.memo(0, 3, 1)?.items[0].text, "옛 노트"); XCTAssertEqual(w.memo(0, 3, 1)?.items[0].author, "Lee")
                w.addMemo(0, 3, 1, "노트에 단 답글", author: "홍길동")
                w.editMemo(0, 4, 1, w.memo(0, 4, 1)!.items[0].id, "고친 노트")
            }
            try w.set(0, [(2, 2, "777")], cursor: (0, 2, 2))
            let d = try w.serialized(); try out("memo-\(f)", d)
            let r = try Workbook(data: d)
            XCTAssertEqual(try Workbook.digest(d), try Workbook.digest(r.serialized()))
            XCTAssertEqual(MemoText.digest(r.memoThreads()), MemoText.digest(w.memoThreads()))
            XCTAssertEqual(r.memo(0, 2, 2)?.items.map(\.text), ["이 숫자 근거가 무엇입니까?\n둘째 줄 <&>", "견적서 3쪽입니다"]); XCTAssertEqual(r.memo(0, 5, 5)?.done, true)
            // 다시 열어 고치고 지운다.
            r.deleteMemo(0, 5, 5, r.memo(0, 5, 5)!.items[0].id); r.addMemo(0, 2, 2, "확인했습니다", author: "박")
            r.deleteMemo(1, 1, 1, r.memo(1, 1, 1)!.items[0].id)
            let d2 = try r.serialized(); try out("memo2-\(f)", d2)
            let q = try Workbook(data: d2); XCTAssertEqual(q.memo(0, 2, 2)?.items.count, 3); XCTAssertNil(q.memo(0, 5, 5)); XCTAssertTrue(q.memos(1).isEmpty)
            while w.undo() != nil {}
            XCTAssertFalse(w.isDirty); XCTAssertEqual(try Workbook.digest(w.serialized()), before)
        }
    }
}
