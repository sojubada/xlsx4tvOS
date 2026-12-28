import Foundation

/// 새 문서의 본보기. 빈 통합 문서에 편집 기능으로 채운다.
enum SheetTemplates {
    static let list: [(String, (Data) throws -> Data)] = [
        ("가계부", { try build($0, "가계부", ["날짜", "분류", "내용", "수입", "지출", "남은 돈"], widths: [13, 12, 26, 14, 14, 15], rows: 20, money: 4...6) { r in
            [0: r == 2 ? "2027-01-01" : "", 1: "", 5: r == 2 ? "=D2-E2" : "=IF(AND(D\(r)=\"\",E\(r)=\"\"),\"\",SUM(D$2:D\(r))-SUM(E$2:E\(r)))"]
        } total: { [2: "합계", 3: "=SUM(D2:D\($0))", 4: "=SUM(E2:E\($0))", 5: "=D\($0 + 1)-E\($0 + 1)"] } }),
        ("견적서", { try build($0, "견적", ["번호", "품명", "규격", "수량", "단가", "금액"], widths: [8, 28, 18, 10, 14, 16], rows: 12, money: 5...6) { r in
            [0: "\(r - 1)", 5: "=IF(D\(r)=\"\",\"\",D\(r)*E\(r))"]
        } total: { [1: "합계", 5: "=SUM(F2:F\($0))"] } }),
        ("할 일 목록", { try build($0, "할 일", ["할 일", "맡은 이", "시작", "마감", "상태", "비고"], widths: [34, 12, 13, 13, 10, 24], rows: 20, money: nil) { _ in [:] } total: { _ in [:] } }),
        ("출석부", { d in
            let days = (1...31).map(String.init)
            return try build(d, "출석", ["이름"] + days + ["출석"], widths: [14] + days.map { _ in 4 } + [8], rows: 25, money: nil) { r in [32: "=COUNTIF(B\(r):AF\(r),\"○\")"] } total: { _ in [:] }
        }),
    ]
    private static func build(_ blank: Data, _ name: String, _ head: [String], widths: [Double], rows: Int, money: ClosedRange<Int>?, _ line: (Int) -> [Int: String], total: (Int) -> [Int: String]) throws -> Data {
        let w = try Workbook(data: blank), z = (0, 1, 1), last = rows + 1, n = head.count
        try w.renameSheet(0, name, cursor: z)
        var c = head.enumerated().map { Workbook.Clip(row: 1, col: $0.offset + 1, text: $0.element, style: nil) }
        for r in 2...last { for (k, t) in line(r) where !t.isEmpty { c.append(.init(row: r, col: k + 1, text: t, style: nil)) } }
        let sum = total(last)
        for (k, t) in sum { c.append(.init(row: last + 1, col: k + 1, text: t, style: nil)) }
        try w.paste(0, c, cursor: z)
        let end = sum.isEmpty ? last : last + 1, all: Set<String> = ["left", "right", "top", "bottom"]
        try w.format(0, rows: 1...end, cols: 1...n, CellPatch(edges: .init(sides: all, style: "thin", color: 0xBFBFBF)), cursor: z)
        try w.format(0, rows: 1...1, cols: 1...n, CellPatch(bold: true, color: .some(0xFFFFFF), fill: .some(0x217346), align: "center"), cursor: z)
        if let m = money { try w.format(0, rows: 2...end, cols: m, CellPatch(format: .comma), cursor: z) }
        if !sum.isEmpty { try w.format(0, rows: end...end, cols: 1...n, CellPatch(bold: true, fill: .some(0xE2EFDA)), cursor: z) }
        for (i, x) in widths.enumerated() { try w.colWidth(0, i + 1...i + 1, x, cursor: z) }
        if name == "할 일" { try w.validate(0, .init(rows: 2...last, cols: 5...5), list: "대기,진행,끝남", cursor: z) }
        try w.freeze(0, row: 2, col: 1, cursor: z)
        try w.printName(0, area: false, "$1:$1", cursor: z)
        return try w.serialized()
    }
}

/// 머리글·바닥글의 부호(&L &C &R, &P …)를 푼다.
enum HeaderFooter {
    static func parts(_ t: String, page: Int, of: Int, sheet: String, file: String, date: Date = Date()) -> (left: String, center: String, right: String) {
        var out = ["L": "", "C": "", "R": ""], at = "C"
        let s = Array(t); var i = 0
        func stamp(_ f: String) -> String { let d = DateFormatter(); d.locale = Locale(identifier: "ko_KR"); d.dateFormat = f; return d.string(from: date) }
        while i < s.count {
            guard s[i] == "&", i + 1 < s.count else { out[at]!.append(s[i]); i += 1; continue }
            let c = s[i + 1]; i += 2
            switch c {
            case "L", "C", "R": at = String(c)
            case "P": out[at]! += String(page)
            case "N": out[at]! += String(of)
            case "D": out[at]! += stamp("yyyy-MM-dd")
            case "T": out[at]! += stamp("H:mm")
            case "A": out[at]! += sheet
            case "F": out[at]! += file
            case "&": out[at]! += "&"
            case "\"": while i < s.count, s[i] != "\"" { i += 1 }; i += 1
            case "K": i = min(s.count, i + 6)
            case _ where c.isNumber: while i < s.count, s[i].isNumber { i += 1 }
            default: break            // 굵게·밑줄 같은 모양 부호와 그림
            }
        }
        return (out["L"]!, out["C"]!, out["R"]!)
    }
}
