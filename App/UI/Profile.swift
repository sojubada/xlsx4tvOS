import UIKit

enum AppMain {
    /// 계산 — 모눈종이와 초록. 모서리는 칸처럼 각지다.
    static let profile = AppProfile(
        name: "xlsx4tvOS", title: "계산", tagline: "칸을 고르고 바로 치면\n수식까지 다시 계산하는 엑셀(xlsx) 편집기", ext: "xlsx",
        accent: Theme.rgb(0x4FD39A), accentSoft: Theme.rgb(0x1D4635), desk: Theme.rgb(0x13241C), radius: 3, blank: "blank",
        motif: { c, r in
            let w: CGFloat = 144, h: CGFloat = 72
            c.setStrokeColor(Theme.rgb(0x4FD39A, 0.20).cgColor); c.setLineWidth(2)
            var x: CGFloat = 0
            while x <= r.maxX { c.move(to: CGPoint(x: x, y: 0)); c.addLine(to: CGPoint(x: x, y: r.maxY)); x += w }
            var y: CGFloat = 0
            while y <= r.maxY { c.move(to: CGPoint(x: 0, y: y)); c.addLine(to: CGPoint(x: r.maxX, y: y)); y += h }
            c.strokePath()
            // 채워진 칸들이 막대그래프처럼 자란다
            for (k, n) in [2, 3, 5, 4].enumerated() { for i in 0..<n {
                c.setFillColor(Theme.rgb(0x4FD39A, 0.16 + 0.13 * CGFloat(i)).cgColor)
                c.fill(CGRect(x: CGFloat(k) * w + 2 + w / 1, y: CGFloat(6 - i) * h + 2, width: w - 4, height: h - 4))
            } }
            let sel = CGRect(x: 3 * w, y: 2 * h, width: w, height: h)
            c.setFillColor(Theme.rgb(0xFFC94D).cgColor); c.fill(sel.insetBy(dx: 2, dy: 2))
            c.setStrokeColor(UIColor.white.cgColor); c.setLineWidth(5); c.stroke(sel)
            c.setFillColor(UIColor.white.cgColor); c.fill(CGRect(x: sel.maxX - 8, y: sel.maxY - 8, width: 16, height: 16))
        },
        shortcuts: [("글자·숫자", "고른 칸에 새로 쓰기"), ("F2 · 마우스 두 번", "칸 내용 고치기"), ("Enter · Tab", "아래 · 오른쪽 칸으로"), ("Alt + Enter", "칸 안에서 줄바꿈"), ("= 뒤에 방향키·클릭", "수식에 칸 주소 넣기"),
                    ("⌘/Ctrl + 방향키", "자료의 끝으로"), ("Shift + 방향키", "여러 칸 고르기"), ("⌘/Ctrl + PageUp·Down", "앞 · 다음 시트"), ("⌘/Ctrl + D · R", "아래 · 오른쪽으로 채우기"),
                    ("F8", "모든 기능"), ("Alt + =", "합계 넣기"), ("⌘/Ctrl + K · T", "링크 · 표"), ("Alt + ↓", "목록에서 고르기"), ("⌘/Ctrl + G", "주소로 가기"), ("⌘/Ctrl + ;", "오늘 날짜"), ("Delete", "내용 지우기")],
        open: { raw, ref in
            let csv = ref.name.lowercased().hasSuffix(".csv"), data = csv ? try Workbook.from(csv: raw, blank: blankData()) : raw
            let w = try Workbook(data: data)
            let b = try SheetEngine.open(data).get()
            return { SheetViewController(wb: w, book: b, ref: ref) }
        },
        opens: ["csv"], keeps: ["xlsm"], templates: SheetTemplates.list.map { t in (t.0, { try t.1(blankData()) }) })
    static func blankData() throws -> Data {
        guard let u = Bundle.main.url(forResource: "blank", withExtension: "xlsx") else { throw ZipError("새 문서 본이 없습니다") }
        return try Data(contentsOf: u)
    }
}
