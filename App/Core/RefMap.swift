import Foundation

extension CellRef {
    /// 수식 안의 참조 하나. 행만(1:3)·열만(A:C)인 것도 있다(그때 다른 쪽은 nil).
    struct Ref: Equatable {
        var r0: Int?, c0: Int?, r1: Int?, c1: Int?
        var absR0 = false, absC0 = false, absR1 = false, absC1 = false
        var range = false
        var text: String {
            func one(_ r: Int?, _ c: Int?, _ ar: Bool, _ ac: Bool) -> String { (c.map { (ac ? "$" : "") + letters($0) } ?? "") + (r.map { (ar ? "$" : "") + String($0) } ?? "") }
            return one(r0, c0, absR0, absC0) + (range ? ":" + one(r1, c1, absR1, absC1) : "")
        }
    }

    /// 수식의 참조를 하나씩 넘겨 바꾼다. sheet 는 참조 앞의 시트 이름(없으면 nil). 돌려준 글로 갈아 끼운다(nil = 그대로).
    static func map(_ f: String, _ change: (_ sheet: String?, _ ref: Ref) -> (sheet: String?, text: String)?) -> String {
        let s = Array(f.unicodeScalars), n = s.count
        var out = String.UnicodeScalarView(), i = 0
        func word(_ u: UnicodeScalar) -> Bool { u == "_" || u == "." || u == "\\" || u == "?" || CharacterSet.alphanumerics.contains(u) }
        func str(_ a: Int, _ b: Int) -> String { String(String.UnicodeScalarView(s[a..<b])) }
        /// i 에서 칸·행·열 하나.
        func part(_ at: Int) -> (r: Int?, c: Int?, ar: Bool, ac: Bool, end: Int)? {
            var j = at, ac = false, ar = false, c: Int?, r: Int?
            if j < n, s[j] == "$" { ac = true; j += 1 }
            let c0 = j
            while j < n, j - c0 < 4, ("A"..."Z").contains(s[j]) || ("a"..."z").contains(s[j]) { j += 1 }
            if j > c0 {
                guard j - c0 <= 3 else { return nil }
                c = str(c0, j).uppercased().unicodeScalars.reduce(0) { $0 * 26 + Int($1.value) - 64 }
                guard c! <= maxCol else { return nil }
                if j < n, s[j] == "$" { ar = true; j += 1 }
            } else if ac { ar = true; ac = false }
            let r0 = j
            while j < n, j - r0 < 8, ("0"..."9").contains(s[j]) { j += 1 }
            if j > r0 { r = Int(str(r0, j)); guard let r, (1...maxRow).contains(r) else { return nil } } else if ar { return nil }
            guard c != nil || r != nil else { return nil }
            if j < n, word(s[j]) || s[j] == "(" || s[j] == "!" || s[j] == "[" { return nil }
            return (r, c, ar, ac, j)
        }
        func ref(_ at: Int) -> (Ref, Int)? {
            guard let a = part(at) else { return nil }
            if a.end < n, s[a.end] == ":", let b = part(a.end + 1), (a.r == nil) == (b.r == nil), (a.c == nil) == (b.c == nil) {
                return (Ref(r0: a.r, c0: a.c, r1: b.r, c1: b.c, absR0: a.ar, absC0: a.ac, absR1: b.ar, absC1: b.ac, range: true), b.end)
            }
            guard a.r != nil, a.c != nil else { return nil }
            return (Ref(r0: a.r, c0: a.c, r1: a.r, c1: a.c, absR0: a.ar, absC0: a.ac, absR1: a.ar, absC1: a.ac), a.end)
        }
        func put(_ t: String) { out.append(contentsOf: t.unicodeScalars) }
        while i < n {
            if s[i] == "\"" {
                let a = i; i += 1
                while i < n, s[i] != "\"" { i += 1 }
                i = min(n, i + 1); put(str(a, i)); continue
            }
            // 시트 이름이 붙은 참조
            var name: String?, after = i
            if s[i] == "'" {
                var j = i + 1, t = ""
                while j < n { if s[j] == "'" { if j + 1 < n, s[j + 1] == "'" { t += "'"; j += 2; continue }; break }; t.unicodeScalars.append(s[j]); j += 1 }
                if j + 1 < n, s[j + 1] == "!" { name = t; after = j + 2 } else { put(str(i, min(n, j + 1))); i = min(n, j + 1); continue }
            } else if word(s[i]) || s[i] == "$" {
                if let (r, e) = ref(i) {
                    if let c = change(nil, r) { put((c.sheet.map { quoted($0) + "!" } ?? "") + c.text) } else { put(str(i, e)) }
                    i = e; continue
                }
                var j = i
                while j < n, word(s[j]) || s[j] == "$" { j += 1 }
                if j < n, s[j] == "!" { name = str(i, j); after = j + 1 } else { put(str(i, max(j, i + 1))); i = max(j, i + 1); continue }
            } else if s[i] == "[" {
                // 표 참조([열 이름])·다른 파일은 건드리지 않는다.
                var depth = 0, j = i
                while j < n { if s[j] == "[" { depth += 1 } else if s[j] == "]" { depth -= 1; if depth == 0 { j += 1; break } }; j += 1 }
                while j < n, word(s[j]) || s[j] == "!" || s[j] == "$" { j += 1 }
                put(str(i, j)); i = j; continue
            } else { out.append(s[i]); i += 1; continue }
            if let name, let (r, e) = ref(after) {
                if let c = change(name, r) { put((c.sheet.map { quoted($0) + "!" } ?? "") + c.text) } else { put(str(i, e)) }
                i = e
            } else {
                // 이름!이름 이나 #REF! 는 시트 이름만 바꿀 수 있게 넘긴다.
                if let name, let c = change(name, Ref()), let sh = c.sheet, sh != name { put(quoted(sh) + "!") } else { put(str(i, after)) }
                i = after
            }
        }
        return String(out)
    }

    static func quoted(_ s: String) -> String {
        let plain = s.range(of: "^[A-Za-z_가-힣][A-Za-z0-9_.가-힣]*$", options: .regularExpression) != nil && s.range(of: "^[A-Za-z]{1,3}[0-9]+$", options: .regularExpression) == nil && s.range(of: "^[RrCc]$", options: .regularExpression) == nil
        return plain ? s : "'" + s.replacingOccurrences(of: "'", with: "''") + "'"
    }

    /// at 자리에 n 줄을 넣거나(n > 0) at 부터 −n 줄을 지울 때(n < 0) 구간이 어떻게 되는가. 다 지워지면 nil.
    static func slide(_ a: Int, _ b: Int, at: Int, by n: Int) -> (Int, Int)? {
        if n >= 0 { return (a >= at ? a + n : a, b >= at ? b + n : b) }
        let k = -n, last = at + k - 1
        if a >= at, b <= last { return nil }
        return (a < at ? a : a > last ? a - k : at, b < at ? b : b > last ? b - k : at - 1)
    }
    static func slide(_ r: Ref, row: Bool, at: Int, by n: Int) -> String? {
        var x = r
        if row {
            guard let a = r.r0, let b = r.r1 else { return nil }
            guard let (p, q) = slide(min(a, b), max(a, b), at: at, by: n), q <= maxRow else { return "#REF!" }
            x.r0 = p; x.r1 = q
        } else {
            guard let a = r.c0, let b = r.c1 else { return nil }
            guard let (p, q) = slide(min(a, b), max(a, b), at: at, by: n), q <= maxCol else { return "#REF!" }
            x.c0 = p; x.c1 = q
        }
        return x.text
    }
    /// 띄어쓰기로 이어진 범위들(sqref).
    static func slide(list: String, row: Bool, at: Int, by n: Int) -> String {
        list.split(separator: " ").compactMap { p -> String? in
            var got: String?
            _ = map(String(p)) { _, r in got = slide(r, row: row, at: at, by: n) ?? r.text; return nil }
            return got == "#REF!" ? nil : got
        }.joined(separator: " ")
    }
    /// 범위 글 → 네 모서리.
    static func box(_ t: String) -> (r0: Int, c0: Int, r1: Int, c1: Int)? {
        var got: (Int, Int, Int, Int)?
        _ = map(t.trimmingCharacters(in: .whitespaces)) { _, r in
            if got == nil { got = (min(r.r0 ?? 1, r.r1 ?? 1), min(r.c0 ?? 1, r.c1 ?? 1), max(r.r0 ?? maxRow, r.r1 ?? maxRow), max(r.c0 ?? maxCol, r.c1 ?? maxCol)) }
            return nil
        }
        return got.map { (r0: $0.0, c0: $0.1, r1: $0.2, c1: $0.3) }
    }
    static func area(_ rows: ClosedRange<Int>, _ cols: ClosedRange<Int>, abs: Bool = false) -> String {
        func n(_ r: Int, _ c: Int) -> String { abs ? "$" + letters(c) + "$" + String(r) : name(r, c) }
        let a = n(rows.lowerBound, cols.lowerBound), b = n(rows.upperBound, cols.upperBound)
        return a == b ? a : a + ":" + b
    }
}
