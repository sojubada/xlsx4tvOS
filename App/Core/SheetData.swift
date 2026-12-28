import Foundation

/// 화면에 보이는 값(엔진이 계산한 것). 정렬·필터·중복 지우기가 이것으로 견준다.
enum CellKey: Equatable {
    case number(Double), text(String), blank
    static func less(_ a: CellKey, _ b: CellKey) -> Bool {
        switch (a, b) {
        case (.number(let x), .number(let y)): return x < y
        case (.text(let x), .text(let y)): return x.localizedStandardCompare(y) == .orderedAscending
        case (.number, .text): return true
        default: return false
        }
    }
}

extension Workbook {
    /// 고른 범위의 첫 줄이 제목 줄로 보이는가(첫 줄은 모두 글이고, 아래에 숫자가 있거나 서식이 다르다).
    func looksLikeHeader(_ s: Int, _ a: Area, _ v: (Int, Int) -> CellKey) -> Bool {
        guard a.rows.count > 1 else { return false }
        let r = a.rows.lowerBound
        guard a.cols.allSatisfy({ if case .text = v(r, $0) { return true }; return false }) else { return false }
        return a.cols.contains { c in if case .number = v(r + 1, c) { return true }; return style(s, r, c) != style(s, r + 1, c) }
    }
    /// 행 단위로 정렬한다. 빈 칸은 늘 맨 아래.
    func sort(_ s: Int, _ a: Area, by keys: [(col: Int, desc: Bool)], header: Bool, _ v: (Int, Int) -> CellKey, cursor: Cursor) throws {
        let lo = a.rows.lowerBound + (header ? 1 : 0)
        guard lo < a.rows.upperBound else { return }
        let area = Area(rows: lo...a.rows.upperBound, cols: a.cols)
        guard !merges(s).contains(where: { $0.rows.overlaps(area.rows) && $0.cols.overlaps(area.cols) }) else { throw ZipError("합친 칸이 있으면 정렬할 수 없습니다. 먼저 칸을 나눠 주십시오.") }
        let k = Dictionary(uniqueKeysWithValues: area.rows.map { r in (r, keys.map { v(r, $0.col) }) })
        let order = area.rows.sorted { p, q in
            for (i, key) in keys.enumerated() {
                let x = k[p]![i], y = k[q]![i]
                if x == y { continue }
                if x == .blank { return false }
                if y == .blank { return true }
                if CellKey.less(x, y) { return !key.desc }
                if CellKey.less(y, x) { return key.desc }
            }
            return p < q
        }
        try rearrange(s, area, order.map { $0 }, cursor: cursor)
    }
    /// order[i] 행을 i 번째 자리로. 모자라면 비운다.
    private func rearrange(_ s: Int, _ a: Area, _ order: [Int], cursor: Cursor) throws {
        var out: [(row: Int, col: Int, from: (row: Int, col: Int)?)] = []
        for (i, r) in a.rows.enumerated() {
            let from = order.indices.contains(i) ? order[i] : nil
            if from == r { continue }
            for c in a.cols { out.append((r, c, from.map { ($0, c) })) }
        }
        if !out.isEmpty { try move(s, out, cursor: cursor) }
    }
    /// 보이는 글이 모두 같은 줄을 하나만 남긴다. 지운 줄 수.
    func dedupe(_ s: Int, _ a: Area, header: Bool, _ text: (Int, Int) -> String, cursor: Cursor) throws -> Int {
        var seen = Set<[String]>(), keep: [Int] = []
        for r in a.rows {
            if header, r == a.rows.lowerBound { keep.append(r); continue }
            if seen.insert(a.cols.map { text(r, $0).lowercased() }).inserted { keep.append(r) }
        }
        let n = a.rows.count - keep.count
        if n > 0 { try rearrange(s, a, keep, cursor: cursor) }
        return n
    }
    /// 한 열의 글을 나눠 오른쪽 칸들에 적는다.
    func splitText(_ s: Int, rows: ClosedRange<Int>, col: Int, by sep: String, cursor: Cursor) throws -> Int {
        var out: [Clip] = [], wide = 0
        for r in rows {
            let t = try editText(s, r, col)
            guard !t.isEmpty, !t.hasPrefix("="), t.contains(sep) else { continue }
            var l = Self.fields(t, sep)
            if sep == " " { l = l.filter { !$0.isEmpty } }
            wide = max(wide, l.count)
            for (k, x) in l.enumerated() { out.append(Clip(row: r, col: col + k, text: x.trimmingCharacters(in: .whitespaces), style: nil)) }
        }
        if !out.isEmpty { try paste(s, out, cursor: cursor) }
        return wide
    }
    private static func fields(_ t: String, _ sep: String) -> [String] { sep.count == 1 ? Csv.parse(t, sep.first!).first ?? [] : t.components(separatedBy: sep) }

    /// 앞의 한두 칸을 보고 이어 채운다: 숫자는 같은 간격, 날짜는 하루씩, "1월"·"3번"처럼 숫자가 든 글, 요일.
    func fillSeries(_ s: Int, _ a: Area, down: Bool, cursor: Cursor) throws {
        let lines = down ? Array(a.cols) : Array(a.rows), run = down ? a.rows : a.cols
        guard run.count > 1 else { return }
        var out: [Clip] = []
        for l in lines {
            func at(_ i: Int) -> (Int, Int) { down ? (run.lowerBound + i, l) : (l, run.lowerBound + i) }
            let (r0, c0) = at(0), (r1, c1) = at(1), t0 = try editText(s, r0, c0), t1 = run.count > 2 ? try editText(s, r1, c1) : "", st = style(s, r0, c0)
            guard !t0.isEmpty else { continue }
            let start = t1.isEmpty ? 1 : 2
            let next: (Int) -> String
            func num(_ t: String) -> Double? { if case .number(let d, _) = Self.interpret(t, date1904: date1904) { return d }; return nil }
            if t0.hasPrefix("=") { next = { i in let (r, c) = at(i); return "=" + CellRef.shift(String(t0.dropFirst()), dr: r - r0, dc: c - c0) } }
            else if let x = num(t0) {
                let step = num(t1).map { $0 - x } ?? 1, date = Self.isDate(formatCode(Int(st) ?? 0)) || t0.contains("-") && t0.count >= 8
                next = { i in let v = x + step * Double(i); return date ? Self.dateText(v, date1904: self.date1904) : Self.trim((v * 1e10).rounded() / 1e10) }
            } else if let g = [["월", "화", "수", "목", "금", "토", "일"], ["월요일", "화요일", "수요일", "목요일", "금요일", "토요일", "일요일"], ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]].first(where: { $0.contains(t0) }), let k = g.firstIndex(of: t0) { next = { g[(k + $0) % 7] } }
            else if let m = t0.range(of: "[0-9]+(?=[^0-9]*$)", options: .regularExpression), let x = Int(t0[m]) {
                let step = t1.range(of: "[0-9]+(?=[^0-9]*$)", options: .regularExpression).flatMap { Int(t1[$0]) }.map { $0 - x } ?? 1, wide = t0[m].hasPrefix("0") ? t0[m].count : 0
                let cycle = t0.hasSuffix("월") ? 12 : t0.hasSuffix("분기") ? 4 : 0
                next = { i in
                    var v = x + step * i; if cycle > 0 { v = ((v - 1) % cycle + cycle) % cycle + 1 }
                    let n = String(v); return t0.replacingCharacters(in: m, with: String(repeating: "0", count: max(0, wide - n.count)) + n)
                }
            } else { next = { _ in t0 } }
            for i in start..<run.count { let (r, c) = at(i); out.append(Clip(row: r, col: c, text: next(i), style: st)) }
        }
        try paste(s, out, cursor: cursor)
    }

    /// 모두 바꾸기(수식 안의 글도). 바꾼 칸 수.
    func replaceAll(_ list: [Int], _ find: String, _ with: String, in a: Area?, matchCase: Bool, cursor: Cursor) throws -> Int {
        guard !find.isEmpty else { return 0 }
        var n = 0
        for s in list where !sheets[s].part.isEmpty {
            var out: [Clip] = []
            for r in sheetRoot(s)?.child("sheetData")?.children ?? [] { for c in r.children where c.local == "c" {
                guard let p = c.attr("r").flatMap(CellRef.parse), a.map({ $0.rows.contains(p.row) && $0.cols.contains(p.col) }) ?? true, c.child("f")?.attr("t") != "array" else { continue }
                let t = try editText(s, p.row, p.col), u = t.replacingOccurrences(of: find, with: with, options: matchCase ? [] : .caseInsensitive)
                if t != u { out.append(Clip(row: p.row, col: p.col, text: u, style: style(s, p.row, p.col))) }
            } }
            if !out.isEmpty { try paste(s, out, cursor: (s, cursor.1, cursor.2)); n += out.count }
        }
        return n
    }

    /// 여러 시트의 순서를 지켜 새 통합 문서로(CSV 열기).
    static func from(csv d: Data, blank: Data) throws -> Data {
        let t = Csv.text(d)
        let first = t.prefix { !$0.isNewline }, sep: Character = first.filter { $0 == "\t" }.count > first.filter { $0 == "," }.count ? "\t" : first.contains(",") ? "," : first.contains(";") ? ";" : ","
        let rows = Csv.parse(t, sep), w = try Workbook(data: blank)
        var cells: [Clip] = []
        for (r, l) in rows.enumerated() { for (c, v) in l.enumerated() where !v.isEmpty { cells.append(Clip(row: r + 1, col: c + 1, text: v.hasPrefix("=") ? "'" + v : v, style: nil)) } }
        // 한 번에 고칠 수 있는 칸 수에 맞춰 나눠 넣는다.
        for i in stride(from: 0, to: cells.count, by: 50_000) { try w.paste(0, Array(cells[i..<min(cells.count, i + 50_000)]), cursor: (0, 1, 1)) }
        return try w.serialized()
    }
}

enum Csv {
    /// UTF-8 이 아니면 한글 윈도(CP949)로 본다.
    static func text(_ d: Data) -> String {
        var b = d
        if b.starts(with: [0xEF, 0xBB, 0xBF]) { b = b.dropFirst(3) }
        if b.starts(with: [0xFF, 0xFE]) || b.starts(with: [0xFE, 0xFF]) { return String(data: d, encoding: .utf16) ?? "" }
        if let s = String(data: b, encoding: .utf8) { return s }
        #if canImport(Darwin)
        let k = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.dosKorean.rawValue)))
        if let s = String(data: b, encoding: k) { return s }
        #endif
        return String(decoding: b, as: UTF8.self)
    }
    static func parse(_ t: String, _ sep: Character) -> [[String]] {
        var rows: [[String]] = [], row: [String] = [], cur = "", quoted = false, it = Array(t)[...]
        while let c = it.popFirst() {
            if quoted {
                if c == "\"" { if it.first == "\"" { cur.append("\""); it.removeFirst() } else { quoted = false } } else { cur.append(c) }
            } else if c == "\"", cur.isEmpty { quoted = true }
            else if c == sep { row.append(cur); cur = "" }
            else if c.isNewline { row.append(cur); cur = ""; rows.append(row); row = [] }
            else { cur.append(c) }
        }
        if !cur.isEmpty || !row.isEmpty { row.append(cur); rows.append(row) }
        return rows
    }
    /// 엑셀이 한글을 알아보게 BOM 을 붙인다.
    static func data(_ rows: [[String]]) -> Data {
        Data([0xEF, 0xBB, 0xBF]) + Data(rows.map { $0.map { v in v.contains(where: { ",\"".contains($0) || $0.isNewline }) ? "\"" + v.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : v }.joined(separator: ",") }.joined(separator: "\r\n").appending("\r\n").utf8)
    }
}
