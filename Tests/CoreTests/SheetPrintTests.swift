import XCTest
@testable import OfficeCore

final class SheetPrintTests: XCTestCase {
    func testSetup() throws {
        let x = try XDocument(Data("""
        <worksheet xmlns="m"><sheetPr><pageSetUpPr fitToPage="1"/></sheetPr><sheetData/><printOptions horizontalCentered="1" gridLines="1"/><pageMargins left="0.25" right="0.25" top="0.5" bottom="0.5" header="0.3" footer="0.3"/>\
        <pageSetup paperSize="8" orientation="landscape" fitToHeight="0"/><rowBreaks count="1"><brk id="20" max="16383" man="1"/></rowBreaks></worksheet>
        """.utf8)).root
        let s = SheetPrintSetup(sheet: x, names: [("_xlnm.Print_Area", "'가, 나!'!$B$2:$D$40,'가, 나!'!$F$1:$F$9"), ("_xlnm.Print_Titles", "'가, 나!'!$A:$A,'가, 나!'!$1:$2")])
        XCTAssertEqual(s.landscape, true); XCTAssertEqual(s.paper, 8); XCTAssertEqual(s.fitWide, 1); XCTAssertEqual(s.fitTall, 0); XCTAssertEqual(s.left, 18); XCTAssertEqual(s.top, 36)
        XCTAssertTrue(s.gridLines && s.centerH && !s.centerV); XCTAssertEqual(s.rowBreaks, [20])
        XCTAssertEqual(s.areas, [.init(rows: 2...40, cols: 2...4), .init(rows: 1...9, cols: 6...6)]); XCTAssertEqual(s.titleRows, 1...2); XCTAssertEqual(s.titleCols, 1...1)
        XCTAssertEqual(SheetPrintSetup.areas("#REF!").count, 0)
    }
    func testPaging() {
        let area = SheetPrintSetup.Area(rows: 1...100, cols: 1...10)
        func pages(_ s: SheetPrintSetup, _ m: SheetPaging.Mode) -> [SheetPaging.Page] { SheetPaging.pages(area, setup: s, mode: m, width: 500, height: 700, colWidth: { _ in 100 }, rowHeight: { _ in 20 }) }
        var s = SheetPrintSetup()
        // 폭 1000 → 절반으로 줄여 한 쪽에 70줄.
        XCTAssertEqual(pages(s, .width).map(\.area.rows), [1...70, 71...100])
        // 원래 크기: 열 5개씩 2, 행 35개씩 3. 아래로 먼저.
        let f = pages(s, .file)
        XCTAssertEqual(f.count, 6); XCTAssertEqual(f[1].area, .init(rows: 36...70, cols: 1...5)); XCTAssertEqual(f[3].area.cols, 6...10)
        XCTAssertEqual(pages(s, .whole).count, 1)
        s.titleRows = 1...2; s.rowBreaks = [10]
        let t = pages(s, .width)
        XCTAssertEqual(t.map(\.area.rows), [1...10, 11...78, 79...100]); XCTAssertNil(t[0].titleRows); XCTAssertEqual(t[1].titleRows, 1...2)
        s.fitWide = 1; s.fitTall = 1
        XCTAssertEqual(pages(s, .file).count, 1); XCTAssertLessThanOrEqual(pages(s, .file)[0].scale * 2000, 700)
        s.fitTall = 0; XCTAssertEqual(Set(pages(s, .file).map(\.area.cols)), [1...10])
        // 한 줄이 쪽보다 커도 멈추지 않는다.
        XCTAssertEqual(SheetPaging.split(1...3, { _ in 900 }, limit: 100, breaks: []), [1...1, 2...2, 3...3])
    }
}
