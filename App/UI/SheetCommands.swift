import UIKit

/// 모든 기능(F8) — 엑셀의 리본에 있는 것들을 묶음으로.
extension SheetViewController {
    typealias Area = Workbook.Area
    var area: Area { let s = grid.selection; return Area(rows: s.rows, cols: s.cols) }
    /// 한 칸만 골랐으면 그 칸이 든 자료 덩어리(빈 줄로 둘러싸인 범위)를 쓴다.
    var dataArea: Area {
        let a = area
        guard a.rows.count * a.cols.count == 1 else {
            // 열 머리글을 눌러 고른 큰 범위는 쓰인 데까지만.
            return Area(rows: a.rows.lowerBound...max(a.rows.lowerBound, min(a.rows.upperBound, grid.lastUsed.row)), cols: a.cols.lowerBound...max(a.cols.lowerBound, min(a.cols.upperBound, grid.lastUsed.col)))
        }
        var r0 = a.rows.lowerBound, r1 = r0, c0 = a.cols.lowerBound, c1 = c0
        func any(_ rs: ClosedRange<Int>, _ cs: ClosedRange<Int>) -> Bool { rs.contains { r in cs.contains { c in value(r, c) != .blank } } }
        var grew = true
        while grew, (r1 - r0) * (c1 - c0) < 200_000 {
            grew = false
            if r0 > 1, any(r0 - 1...r0 - 1, max(1, c0 - 1)...min(grid.cols, c1 + 1)) { r0 -= 1; grew = true }
            if r1 < grid.rows, any(r1 + 1...r1 + 1, max(1, c0 - 1)...min(grid.cols, c1 + 1)) { r1 += 1; grew = true }
            if c0 > 1, any(max(1, r0 - 1)...min(grid.rows, r1 + 1), c0 - 1...c0 - 1) { c0 -= 1; grew = true }
            if c1 < grid.cols, any(max(1, r0 - 1)...min(grid.rows, r1 + 1), c1 + 1...c1 + 1) { c1 += 1; grew = true }
        }
        return Area(rows: r0...r1, cols: c0...c1)
    }
    func value(_ r: Int, _ c: Int) -> CellKey {
        guard let i = grid.book.cellInfo(sheet: grid.sheet, row: r, col: c), i.kind != 0 else { return .blank }
        if i.kind == 1 { return .number(i.num_value) }
        let t = sheetString(i.display_text); return t.isEmpty ? .blank : .text(t)
    }
    func shown(_ r: Int, _ c: Int) -> String { grid.book.cellInfo(sheet: grid.sheet, row: r, col: c).map { sheetString($0.display_text) } ?? "" }

    /// 문서를 바꾸고 다시 그린다. 실패하면 까닭을 보여 주고 문서는 그대로다.
    func act(_ what: String, then: (() -> Void)? = nil, _ f: () throws -> Void) {
        commitEditing()
        guard !busy else { return toast("계산이 끝난 뒤 다시 해 주십시오") }
        let t = CACurrentMediaTime()
        do {
            try f()
            DiagLog.info(.edit, "command", detail: "\(what) sheet=\(grid.sheet) rev=\(wb.revision) ms=\(Int((CACurrentMediaTime() - t) * 1000))")
            grid.object = nil; picked = nil
            recalc(then: then)
        } catch { DiagLog.warn(.edit, "command refused", detail: "\(what) — \(error.localizedDescription)"); message(what, error.localizedDescription) }
    }

    var sheetCommands: [CommandGroup] {
        let a = area, l = look(), s = grid.sheet, many = a.rows.count * a.cols.count > 1, me = "\(CellRef.area(a.rows, a.cols))"
        let cell = CommandGroup(title: "서식", icon: "ic.ch.font", items: [Command]([
            Command("글꼴", hint: l.font) { self.pickFont(l.font) { f in self.paint(CellPatch(font: f)) } },
            Command("글자 크기", hint: Workbook.trim(l.size)) { self.askSize() },
            Command("글자 크게") { self.paint(CellPatch(size: TextSizes.step(l.size, 1))) }, Command("글자 작게") { self.paint(CellPatch(size: TextSizes.step(l.size, -1))) },
            Command("굵게", on: l.bold, hint: "⌘/Ctrl+B") { self.paint(CellPatch(bold: !l.bold)) }, Command("기울임", on: l.italic, hint: "⌘/Ctrl+I") { self.paint(CellPatch(italic: !l.italic)) },
            Command("밑줄", on: l.underline, hint: "⌘/Ctrl+U") { self.paint(CellPatch(underline: !l.underline)) }, Command("취소선", on: l.strike, hint: "⌘/Ctrl+5") { self.paint(CellPatch(strike: !l.strike)) },
            Command("글자 색") { self.pickColor(fill: false) }, Command("칸 색") { self.pickColor(fill: true) },
            Command("테두리") { self.borderMenu() }, Command("숫자 모양") { self.pickFormat() },
            Command("표시 형식 직접 적기") { self.askFormat() }, Command("칸 스타일") { self.styleMenu() },
            Command("서식 복사", hint: "그다음 바를 곳에서 ‘서식 바르기’") { self.copyStyle() }, Command("서식 바르기", enabled: self.brushStyle != nil) { self.pasteStyle() },
            Command("서식 지우기") { self.paint(CellPatch(clear: true)) },
        ]))
        let align = CommandGroup(title: "맞춤·칸", icon: "ic.pa.alignc", items: [Command]([
            Command("왼쪽", on: l.align == "left") { self.paint(CellPatch(align: "left")) }, Command("위쪽", on: l.vertical == "top") { self.paint(CellPatch(vertical: "top")) },
            Command("가운데", on: l.align == "center") { self.paint(CellPatch(align: "center")) }, Command("세로 가운데", on: l.vertical == "center") { self.paint(CellPatch(vertical: "center")) },
            Command("오른쪽", on: l.align == "right") { self.paint(CellPatch(align: "right")) }, Command("아래쪽", on: l.vertical.isEmpty || l.vertical == "bottom") { self.paint(CellPatch(vertical: "bottom")) },
            Command("들여쓰기 늘리기") { self.paint(CellPatch(indentBy: 1)) }, Command("들여쓰기 줄이기") { self.paint(CellPatch(indentBy: -1)) },
            Command("자동 줄 바꿈", on: l.wrap) { self.paint(CellPatch(wrap: !l.wrap)) }, Command("글자 방향") { self.rotationMenu() },
            Command("칸 합치기·나누기", hint: me) { self.mergeCells() }, Command("합치고 가운데 맞춤", enabled: many) { self.mergeCells(center: true) },
            Command("행 높이") { self.askHeight() }, Command("열 너비") { self.askWidth() },
            Command("행 높이 자동") { self.act("행 높이") { try self.wb.rowHeight(s, a.rows, nil, cursor: self.here) } }, Command("열 너비를 내용에 맞추기") { self.fitWidths() },
            Command("행 숨기기") { self.act("행 숨기기") { try self.wb.hide(s, rows: a.rows, true, cursor: self.here) } }, Command("열 숨기기") { self.act("열 숨기기") { try self.wb.hide(s, cols: a.cols, true, cursor: self.here) } },
            Command("숨긴 행 보이기") { self.act("행 보이기") { try self.wb.hide(s, rows: (many ? self.grid.rowsWithHidden(a.rows) : 1...CellRef.maxRow), false, cursor: self.here) } }, Command("숨긴 열 보이기") { self.act("열 보이기") { try self.wb.hide(s, cols: (many ? self.grid.colsWithHidden(a.cols) : 1...max(1, self.grid.lastUsed.col)), false, cursor: self.here) } },
        ]))
        let edit = CommandGroup(title: "편집", icon: "ic.ed.paste", items: [Command]([
            Command("위에 행 넣기", hint: "\(a.rows.count)행") { self.slide(row: true, insert: true) }, Command("왼쪽에 열 넣기", hint: "\(a.cols.count)열") { self.slide(row: false, insert: true) },
            Command("행 지우기", hint: "\(a.rows.count)행") { self.slide(row: true, insert: false) }, Command("열 지우기", hint: "\(a.cols.count)열") { self.slide(row: false, insert: false) },
            Command("복사", hint: "⌘/Ctrl+C") { self.copyCells(cut: false) }, Command("오려 두기", hint: "⌘/Ctrl+X") { self.copyCells(cut: true) },
            Command("붙이기", hint: "⌘/Ctrl+V") { self.pasteCells() }, Command("골라 붙이기", enabled: self.clip != nil) { self.pasteSpecial() },
            Command("이어 채우기", enabled: many, hint: "1, 2, 3… · 월, 화…") { self.act("이어 채우기") { try self.wb.fillSeries(s, a, down: a.rows.count >= a.cols.count || a.cols.count == 1, cursor: self.here) } },
            Command("아래로 채우기", enabled: a.rows.count > 1, hint: "⌘/Ctrl+D") { self.fill(down: true) },
            Command("오른쪽으로 채우기", enabled: a.cols.count > 1, hint: "⌘/Ctrl+R") { self.fill(down: false) }, Command("내용 지우기", hint: "Delete") { self.clearCells() },
            Command("찾기·바꾸기", hint: "⌘/Ctrl+F") { self.askFind() }, Command("주소로 가기", hint: "⌘/Ctrl+G") { self.askGoto() },
        ]))
        let ins = CommandGroup(title: "삽입·개체", icon: "ic.ct.insert", items: [Command]([
            Command("차트 만들기", hint: CellRef.area(dataArea.rows, dataArea.cols)) { self.chartMenu() }, Command("그림 넣기") { self.addPicture() },
            Command("글상자 넣기") { self.askShape("textBox") }, Command("도형 넣기") { self.shapeMenu() },
            Command("표로 만들기·풀기", hint: "⌘/Ctrl+T") { self.tableMenu() }, Command("링크", hint: "⌘/Ctrl+K") { self.askLink() },
            Command("기호") { self.pickSymbol { c in self.type(c) } }, Command("개체 고르기·고치기", enabled: !self.objects.isEmpty, hint: "\(self.objects.count)개") { self.objectMenu() },
        ]))
        let f = CommandGroup(title: "수식", icon: "ic.tb.sum", items: [Command]([
            Command("합계", hint: "Alt+=") { self.autoSum() }, Command("함수 고르기") { self.functionMenu() },
            Command("평균") { self.autoFunc("AVERAGE") }, Command("개수") { self.autoFunc("COUNT") }, Command("최댓값") { self.autoFunc("MAX") }, Command("최솟값") { self.autoFunc("MIN") },
            Command("이름 붙이기", hint: me) { self.askName() }, Command("이름 목록", enabled: !self.wb.names.isEmpty, hint: "\(self.wb.names.count)개") { self.nameMenu() },
            Command("수식 보이기", on: self.showsFormulas) { self.toggleFormulas() }, Command("다시 계산", hint: "F9") { self.recalc() },
        ]))
        let has = wb.filterArea(s) != nil
        let data = CommandGroup(title: "데이터", icon: "ic.tb.sort", items: [Command]([
            Command("오름차순 정렬", hint: "\(CellRef.letters(grid.cursor.col))열") { self.quickSort(false) }, Command("내림차순 정렬", hint: "\(CellRef.letters(grid.cursor.col))열") { self.quickSort(true) },
            Command("여러 기준으로 정렬") { self.sortBy() }, Command(has ? "필터 풀기" : "필터 걸기", on: has) { self.toggleFilter() },
            Command("이 열에서 골라 보기", enabled: has) { self.filterMenu() }, Command("중복된 줄 지우기") { self.dedupe() },
            Command("글을 나눠 여러 열로") { self.splitMenu() }, Command("입력 제한(목록·숫자)") { self.validationMenu() },
            Command("조건부 서식") { self.conditionMenu() }, Command("조건부 서식 지우기", enabled: !self.wb.conditions(s).isEmpty, hint: "\(self.wb.conditions(s).count)개") { self.clearConditions() },
            Command("행 묶기(윤곽)") { self.act("행 묶기") { try self.wb.outline(s, rows: a.rows, 1, cursor: self.here) } }, Command("행 묶음 풀기") { self.act("묶음 풀기") { try self.wb.outline(s, rows: a.rows, -1, cursor: self.here) } },
            Command("열 묶기(윤곽)") { self.act("열 묶기") { try self.wb.outline(s, cols: a.cols, 1, cursor: self.here) } }, Command("열 묶음 풀기") { self.act("묶음 풀기") { try self.wb.outline(s, cols: a.cols, -1, cursor: self.here) } },
        ]))
        let sheet = CommandGroup(title: "시트", icon: "ic.fl.tabs", items: [Command]([
            Command("새 시트") { self.addSheet() }, Command("이름 바꾸기", hint: wb.sheets[s].name) { self.renameSheet() },
            Command("시트 복사") { var n = s; self.act("시트 복사", then: { self.go(n) }) { n = try self.wb.duplicateSheet(s, cursor: self.here) } }, Command("시트 지우기", enabled: wb.sheets.count > 1) { self.deleteSheet() },
            Command("왼쪽으로 옮기기", enabled: s > 0) { self.act("시트 옮기기", then: { self.go(s - 1) }) { try self.wb.moveSheet(s, to: s - 1, cursor: self.here) } }, Command("오른쪽으로 옮기기", enabled: s < wb.sheets.count - 1) { self.act("시트 옮기기", then: { self.go(s + 1) }) { try self.wb.moveSheet(s, to: s + 1, cursor: self.here) } },
            Command("이름표 색") { self.pickTint("이름표 색", none: "색 없음") { c in self.act("이름표 색") { try self.wb.tabColor(s, c, cursor: self.here) } } }, Command("시트 숨기기") { self.act("시트 숨기기", then: { self.go(self.tabs.tabs.first?.index ?? 0) }) { try self.wb.hideSheet(s, true, cursor: self.here) } },
            Command("숨긴 시트 보이기", enabled: wb.sheets.contains { $0.hidden }) { self.unhideSheet() }, Command(wb.isProtected(s) ? "시트 보호 풀기" : "시트 보호(암호 없이)", on: wb.isProtected(s)) { self.act("시트 보호") { try self.wb.protect(s, !self.wb.isProtected(s), cursor: self.here) } },
        ]))
        let frozen = grid.info.is_frozen, lines = wb.viewFlag(s, "showGridLines")
        let page = CommandGroup(title: "보기·쪽", icon: "ic.pg.paper", items: [Command]([
            Command(frozen ? "틀 고정 풀기" : "여기서 틀 고정", on: frozen, hint: frozen ? "" : "\(CellRef.name(grid.cursor.row, grid.cursor.col)) 위·왼쪽") { self.act("틀 고정") { try self.wb.freeze(s, row: frozen ? 1 : self.grid.cursor.row, col: frozen ? 1 : self.grid.cursor.col, cursor: self.here) } },
            Command("첫 행 고정") { self.act("틀 고정") { try self.wb.freeze(s, row: 2, col: 1, cursor: self.here) } },
            Command("눈금선 보기", on: lines) { self.act("눈금선") { try self.wb.setViewFlag(s, "showGridLines", !lines, cursor: self.here) } }, Command("어두운 바탕", on: grid.dark) { self.grid.dark.toggle(); UserDefaults.standard.set(self.grid.dark, forKey: "sheet.dark") },
            Command("인쇄 영역으로 정하기", hint: me) { self.act("인쇄 영역") { try self.wb.printName(s, area: true, CellRef.area(a.rows, a.cols, abs: true), cursor: self.here) }; self.toast("인쇄 영역: \(me)") }, Command("인쇄 영역 없애기", enabled: !wb.printSetup(s).areas.isEmpty) { self.act("인쇄 영역") { try self.wb.printName(s, area: true, nil, cursor: self.here) } },
            Command("쪽마다 되풀이할 제목 행", hint: "\(a.rows.lowerBound)~\(a.rows.upperBound)행") { self.act("제목 행") { try self.wb.printName(s, area: false, "$\(a.rows.lowerBound):$\(a.rows.upperBound)", cursor: self.here) }; self.toast("제목 행을 정했습니다") }, Command("여기서 쪽 나누기·잇기", enabled: a.rows.lowerBound > 1) { var on = false; self.act("쪽 나누기") { on = try self.wb.pageBreak(s, row: a.rows.lowerBound, cursor: self.here) }; self.toast(on ? "\(a.rows.lowerBound)행부터 새 쪽" : "쪽 나누기를 없앴습니다") },
            Command("여백") { self.marginMenu() }, Command("용지 방향") { self.choose("용지 방향", nil, [("세로", "portrait"), ("가로", "landscape")].map { t, v in (t, { self.act("용지 방향") { try self.wb.pageSetup(s, ["orientation": v], cursor: self.here) } }) }) },
            Command("머리글·바닥글(쪽 번호)") { self.askHeaderFooter() },
        ]))
        return [edit, cell, align, ins, f, data, sheet, page]
    }
    var sheetExports: [(title: String, ext: String, make: () throws -> Data)] {
        let g = grid.lastUsed, rows = (1...max(1, g.row)).map { r in (1...max(1, g.col)).map { shown(r, $0) } }
        return [("이 시트를 CSV 로 내보내기", "csv", { Csv.data(rows) })]
    }
    var sheetInfo: DocInfo? { get { wb.info } set { if let i = newValue { do { try wb.setInfo(i, cursor: here); reloadAfterInfo() } catch { message("문서 정보", error.localizedDescription) } } } }
    private func reloadAfterInfo() { markMemos(); refresh() }
    var sheetInspections: [(title: String, count: Int, clear: () -> Void)] {
        let n = wb.memoThreads().count
        return [("메모", n, { for t in self.wb.memoThreads() { if let i = t.items.first { try? self.memoDelete(t.id, i.id) } }; self.markMemos() }),
                ("숨긴 시트", wb.sheets.filter(\.hidden).count, { self.act("숨긴 시트 지우기") { while let i = self.wb.sheets.firstIndex(where: { $0.hidden }) { try self.wb.deleteSheet(i, cursor: (0, 1, 1)) } } })]
    }

    // MARK: 서식

    func askSize() { ask("글자 크기", fields: [("크기", Workbook.trim(look().size), false)]) { v in if let d = Double(v[0]), (1...409).contains(d) { self.paint(CellPatch(size: d)) } } }
    func borderMenu() {
        let styles: [(String, String)] = [("가는 선", "thin"), ("굵은 선", "medium"), ("아주 굵은 선", "thick"), ("점선", "dashed"), ("두 줄", "double")]
        func pick(_ sides: [String]) { choose("선 모양", nil, styles.map { t, v in (t, { self.borders(sides, v) }) }) }
        choose("테두리", "고른 범위의 어디에 그을까요?", [("모든 칸", { pick(["all"]) }), ("바깥쪽만", { pick(["out"]) }), ("안쪽만", { pick(["in"]) }), ("위", { pick(["top"]) }), ("아래", { pick(["bottom"]) }), ("왼쪽", { pick(["left"]) }), ("오른쪽", { pick(["right"]) }), ("선 모두 지우기", { self.borders(["all"], nil) })])
    }
    func borders(_ what: [String], _ style: String?) {
        commitEditing()
        let a = area, w = Set(what), tint: UInt32 = 0
        var out: [(row: Int, col: Int, patch: CellPatch)] = []
        for r in a.rows { for c in a.cols {
            var s = Set<String>()
            let top = r == a.rows.lowerBound, bottom = r == a.rows.upperBound, left = c == a.cols.lowerBound, right = c == a.cols.upperBound
            if w.contains("all") { s = ["left", "right", "top", "bottom"] }
            if w.contains("out") { if top { s.insert("top") }; if bottom { s.insert("bottom") }; if left { s.insert("left") }; if right { s.insert("right") } }
            if w.contains("in") { if !top { s.insert("top") }; if !bottom { s.insert("bottom") }; if !left { s.insert("left") }; if !right { s.insert("right") } }
            if w.contains("top"), top { s.insert("top") }; if w.contains("bottom"), bottom { s.insert("bottom") }; if w.contains("left"), left { s.insert("left") }; if w.contains("right"), right { s.insert("right") }
            if !s.isEmpty { out.append((r, c, CellPatch(edges: .init(sides: s, style: style, color: tint)))) }
        } }
        do { try wb.format(grid.sheet, out, cursor: here); recalc() } catch { message("테두리", error.localizedDescription) }
    }
    func styleMenu() {
        let l: [(String, CellPatch)] = [("보통", CellPatch(clear: true)), ("좋음", CellPatch(color: .some(0x006100), fill: .some(0xC6EFCE))), ("나쁨", CellPatch(color: .some(0x9C0006), fill: .some(0xFFC7CE))), ("보통(주의)", CellPatch(color: .some(0x9C5700), fill: .some(0xFFEB9C))),
            ("제목 1", CellPatch(bold: true, color: .some(0x44546A), size: 15, edges: .init(sides: ["bottom"], style: "thick", color: 0x4472C4))), ("제목 2", CellPatch(bold: true, color: .some(0x44546A), size: 13, edges: .init(sides: ["bottom"], style: "medium", color: 0x8EA9DB))),
            ("표 머리", CellPatch(bold: true, color: .some(0xFFFFFF), fill: .some(0x4472C4), align: "center")), ("입력", CellPatch(color: .some(0x3F3F76), fill: .some(0xFFCC99), edges: .init(sides: ["left", "right", "top", "bottom"], style: "thin", color: 0x7F7F7F))),
            ("계산", CellPatch(bold: true, color: .some(0xFA7D00), fill: .some(0xF2F2F2))), ("합계", CellPatch(bold: true, edges: .init(sides: ["top"], style: "thin", color: 0x4472C4))), ("강조 노랑", CellPatch(fill: .some(0xFFF2CC))), ("강조 파랑", CellPatch(fill: .some(0xDDEBF7))), ("설명 글", CellPatch(italic: true, color: .some(0x7F7F7F)))]
        choose("칸 스타일", nil, l.map { t, p in (t, { self.paint(p) }) })
    }
    func copyStyle() { let a = area; brushStyle = a.rows.prefix(200).map { r in a.cols.prefix(100).map { wb.style(grid.sheet, r, $0) } }; toast("서식을 복사했습니다. 바를 칸을 고르고 ‘서식 바르기’") }
    func pasteStyle() {
        guard let b = brushStyle, let w = b.first?.count, w > 0 else { return }
        let s = area, one = s.rows.count * s.cols.count == 1
        let rows = one ? s.rows.lowerBound...(s.rows.lowerBound + b.count - 1) : s.rows, cols = one ? s.cols.lowerBound...(s.cols.lowerBound + w - 1) : s.cols
        var out: [(row: Int, col: Int, style: String)] = []
        for (i, r) in rows.enumerated() { for (k, c) in cols.enumerated() { out.append((r, c, b[i % b.count][k % w])) } }
        act("서식 바르기") { try self.wb.brush(self.grid.sheet, out, cursor: self.here) }
    }
    func rotationMenu() { choose("글자 방향", nil, [("가로", 0), ("위로 45도", 45), ("위로 세우기", 90), ("아래로 45도", 135), ("아래로 세우기", 180), ("세로쓰기", 255)].map { t, v in (t, { self.paint(CellPatch(rotation: v)) }) }) }
    func mergeCells(center: Bool = false) {
        let a = area, s = grid.sheet
        let inside = wb.merges(s).contains { $0.rows.overlaps(a.rows) && $0.cols.overlaps(a.cols) }
        guard inside || a.rows.count * a.cols.count > 1 else { return toast("합칠 칸을 여러 개 고르십시오 (Shift + 방향키)") }
        let filled = inside ? 0 : a.rows.prefix(1000).reduce(0) { n, r in n + a.cols.prefix(200).filter { value(r, $0) != .blank }.count }
        let go = {
            var on = false
            self.act("칸 합치기") { on = try self.wb.merge(s, a, center: center, cursor: self.here); if on, center { try self.wb.format(s, rows: a.rows.lowerBound...a.rows.lowerBound, cols: a.cols.lowerBound...a.cols.lowerBound, CellPatch(align: "center", vertical: "center"), cursor: self.here) } }
            self.toast(on ? "칸을 합쳤습니다" : "칸을 나눴습니다")
        }
        filled > 1 ? choose("왼쪽 위 칸의 내용만 남습니다", "글이 든 칸 \(filled)개를 합칩니다.", [("합치기", go)]) : go()
    }
    func askHeight() { ask("행 높이", "점(pt). 보통 15 쯤입니다.", fields: [("높이", "", false)]) { v in if let d = Double(v[0]), (1...409).contains(d) { self.act("행 높이") { try self.wb.rowHeight(self.grid.sheet, self.area.rows, d, cursor: self.here) } } } }
    func askWidth() { ask("열 너비", "글자 수. 보통 8.43 입니다.", fields: [("너비", "", false)]) { v in if let d = Double(v[0]), (0.5...255).contains(d) { self.act("열 너비") { try self.wb.colWidth(self.grid.sheet, self.area.cols, d, cursor: self.here) } } } }
    func fitWidths() {
        let cols = Array(area.cols.prefix(60)), last = min(5000, max(1, grid.lastUsed.row))
        let w = cols.map { c in min(80, max(4, (1...last).reduce(0.0) { m, r in
            guard let i = grid.book.cellInfo(sheet: grid.sheet, row: r, col: c), i.kind != 0, i.merge_start_col == i.merge_end_col || i.merge_end_col == 0 else { return m }
            return max(m, sheetString(i.display_text).unicodeScalars.reduce(0) { $0 + ($1.value > 0x1100 ? 2.1 : 1.15) })
        } + 2)) }
        act("열 너비") { for (c, x) in zip(cols, w) { try self.wb.setWidth(self.grid.sheet, c, x, cursor: self.here) } }
    }

    // MARK: 행·열·시트

    func slide(row: Bool, insert: Bool) {
        let a = area, r = row ? a.rows : a.cols, m = wb.memos(grid.sheet).filter { (row ? a.rows : a.cols).contains(row ? $0.row : $0.col) }.count
        let go = { self.act(insert ? "넣기" : "지우기") { try self.wb.slide(self.grid.sheet, row: row, at: r.lowerBound, by: insert ? r.count : -r.count, cursor: self.here) } }
        !insert && m > 0 ? choose("메모 \(m)개도 함께 지워집니다", nil, [("지우기", go)]) : go()
    }
    func rowColMenu() {
        let a = area
        choose("행·열", CellRef.area(a.rows, a.cols), [("위에 \(a.rows.count)행 넣기", { self.slide(row: true, insert: true) }), ("왼쪽에 \(a.cols.count)열 넣기", { self.slide(row: false, insert: true) }), ("\(a.rows.count)행 지우기", { self.slide(row: true, insert: false) }), ("\(a.cols.count)열 지우기", { self.slide(row: false, insert: false) })])
    }
    func addSheet() { let s = grid.sheet; var n = s; act("새 시트", then: { self.go(n) }) { n = try self.wb.addSheet(after: s, cursor: self.here) } }
    func renameSheet() { let s = grid.sheet; ask("시트 이름", fields: [("이름", wb.sheets[s].name, false)]) { v in self.act("이름 바꾸기") { try self.wb.renameSheet(s, v[0], cursor: self.here) } } }
    func deleteSheet() { let s = grid.sheet; choose("‘\(wb.sheets[s].name)’ 시트를 지울까요?", "되돌리기로 살릴 수 있습니다.", [("지우기", { self.act("시트 지우기", then: { self.go(self.tabs.tabs.first { $0.index >= s }?.index ?? self.tabs.tabs.last?.index ?? 0) }) { try self.wb.deleteSheet(s, cursor: self.here) } })]) }
    func unhideSheet() { choose("숨긴 시트", nil, wb.sheets.enumerated().filter { $0.element.hidden }.map { i, x in (x.name, { self.act("시트 보이기", then: { self.go(i) }) { try self.wb.hideSheet(i, false, cursor: self.here) } }) }) }

    // MARK: 붙이기

    func pasteSpecial() {
        guard let k = clip, let f = k.cells.first?.first else { return }
        let s = area, src = k.sheet, b = grid.book
        func put(_ g: (Workbook.Clip) -> Workbook.Clip?, flip: Bool = false) {
            var out: [Workbook.Clip] = []
            for row in k.cells { for c in row {
                let dr = c.row - f.row, dc = c.col - f.col
                guard var x = g(c) else { continue }
                x.row = s.rows.lowerBound + (flip ? dc : dr); x.col = s.cols.lowerBound + (flip ? dr : dc); out.append(x)
            } }
            self.put(out)
        }
        func calc(_ c: Workbook.Clip) -> String {
            guard c.text.hasPrefix("="), let i = b.cellInfo(sheet: src, row: c.row, col: c.col) else { return c.text }
            return i.kind == 1 ? "\(i.num_value)" : sheetString(i.display_text)
        }
        func math(_ sign: String) { act("계산해 붙이기") {
            var out: [Workbook.Clip] = []
            for row in k.cells { for c in row {
                let r = s.rows.lowerBound + c.row - f.row, q = s.cols.lowerBound + c.col - f.col
                guard let x = Double(calc(c)) else { continue }
                let now = try self.wb.editText(self.grid.sheet, r, q), base = now.isEmpty ? "0" : now.hasPrefix("=") ? "(" + now.dropFirst() + ")" : now
                if now.hasPrefix("=") { out.append(.init(row: r, col: q, text: "=\(base)\(sign)\(x)", style: self.wb.style(self.grid.sheet, r, q))) }
                else if case .number(let y) = self.value(r, q) == .blank ? .number(0) : self.value(r, q) { out.append(.init(row: r, col: q, text: "\(sign == "+" ? y + x : sign == "-" ? y - x : sign == "*" ? y * x : y / x)", style: self.wb.style(self.grid.sheet, r, q))) }
            } }
            try self.wb.paste(self.grid.sheet, out, cursor: self.here)
        } }
        choose("골라 붙이기", nil, [
            ("값만", { put { var c = $0; c.text = calc($0); c.style = nil; return c } }), ("값과 서식", { put { var c = $0; c.text = calc($0); return c } }), ("수식만", { put { var c = $0; c.style = nil; if c.text.hasPrefix("=") { c.text = "=" + CellRef.shift(String(c.text.dropFirst()), dr: s.rows.lowerBound - f.row, dc: s.cols.lowerBound - f.col) }; return c } }),
            ("서식만", { self.act("서식 붙이기") { try self.wb.brush(self.grid.sheet, k.cells.joined().map { (row: s.rows.lowerBound + $0.row - f.row, col: s.cols.lowerBound + $0.col - f.col, style: $0.style ?? "0") }, cursor: self.here) } }),
            ("행과 열을 바꿔서(값)", { put({ var c = $0; c.text = calc($0); return c }, flip: true) }), ("더하기", { math("+") }), ("빼기", { math("-") }), ("곱하기", { math("*") }), ("나누기", { math("/") })])
    }
    /// 고른 칸(또는 입력 중인 자리)에 글을 넣는다.
    func type(_ t: String) { if editor == nil { beginEditing(raw(grid.cursor)); editorIsFull() }; editor?.model.insert(t); placeEditor(); refresh() }
    func replace(_ a: String, _ b: String, all: Bool) {
        commitEditing()
        let s = grid.sheet, r = area, inside = r.rows.count * r.cols.count > 1 && !all
        do {
            let n = try wb.replaceAll(all ? wb.sheets.indices.filter { !wb.sheets[$0].hidden } : [s], a, b, in: inside ? r : nil, matchCase: false, cursor: here)
            toast(n == 0 ? "‘\(a)’ 없음" : "\(n)칸을 바꿨습니다"); if n > 0 { recalc() }
        } catch { message("바꾸지 못했습니다", error.localizedDescription) }
    }

    // MARK: 수식

    func autoFunc(_ f: String) {
        commitEditing()
        let s = grid.selection
        if s.rows.count > 1, grid.cursor != grid.anchor { return put(s.cols.map { c in .init(row: s.rows.upperBound + 1, col: c, text: "=\(f)(\(CellRef.name(s.rows.lowerBound, c)):\(CellRef.name(s.rows.upperBound, c)))", style: nil) }) }
        let c = grid.cursor; var r0 = c.row - 1
        while r0 >= 1, case .number = value(r0, c.col) { r0 -= 1 }
        if r0 < c.row - 1 { return put([.init(row: c.row, col: c.col, text: "=\(f)(\(CellRef.name(r0 + 1, c.col)):\(CellRef.name(c.row - 1, c.col)))", style: nil)]) }
        beginEditing("=\(f)()"); editor?.model.moveHorizontal(forward: false, extend: false); refresh()
    }
    func functionMenu() {
        let sets: [(String, [(String, String)])] = [
            ("자주 쓰는 것", [("SUM", "합계"), ("AVERAGE", "평균"), ("COUNT", "숫자 칸 수"), ("COUNTA", "채운 칸 수"), ("MAX", "최댓값"), ("MIN", "최솟값"), ("IF", "조건에 따라"), ("ROUND", "반올림")]),
            ("조건 합계·개수", [("SUMIF", "조건에 맞는 합계"), ("SUMIFS", "여러 조건 합계"), ("COUNTIF", "조건에 맞는 개수"), ("COUNTIFS", "여러 조건 개수"), ("AVERAGEIF", "조건 평균"), ("AVERAGEIFS", "여러 조건 평균"), ("SUMPRODUCT", "곱의 합"), ("SUBTOTAL", "보이는 것만 집계")]),
            ("찾기", [("VLOOKUP", "세로로 찾기"), ("HLOOKUP", "가로로 찾기"), ("XLOOKUP", "찾아 오기"), ("INDEX", "자리로 꺼내기"), ("MATCH", "자리 찾기"), ("CHOOSE", "번호로 고르기"), ("INDIRECT", "글을 주소로")]),
            ("논리", [("IF", "조건"), ("IFS", "여러 조건"), ("AND", "모두 참"), ("OR", "하나라도 참"), ("NOT", "반대"), ("IFERROR", "오류면 대신"), ("SWITCH", "값에 따라")]),
            ("글", [("LEFT", "왼쪽 글자"), ("RIGHT", "오른쪽 글자"), ("MID", "가운데 글자"), ("LEN", "글자 수"), ("TRIM", "빈칸 정리"), ("SUBSTITUTE", "글 바꾸기"), ("TEXT", "모양대로 글로"), ("TEXTJOIN", "이어 붙이기"), ("VALUE", "숫자로")]),
            ("날짜", [("TODAY", "오늘"), ("NOW", "지금"), ("DATE", "날짜 만들기"), ("YEAR", "해"), ("MONTH", "달"), ("DAY", "날"), ("DATEDIF", "날짜 사이"), ("EOMONTH", "달의 끝"), ("NETWORKDAYS", "일하는 날 수"), ("WEEKDAY", "요일")]),
            ("수학·통계", [("ABS", "절댓값"), ("INT", "내림"), ("ROUNDUP", "올림"), ("ROUNDDOWN", "버림"), ("MOD", "나머지"), ("POWER", "거듭제곱"), ("SQRT", "제곱근"), ("MEDIAN", "가운데 값"), ("STDEV.S", "표준 편차"), ("RANK.EQ", "순위"), ("LARGE", "n번째 큰 값")]),
            ("재무", [("PMT", "매달 갚을 돈"), ("FV", "나중 값"), ("PV", "지금 값"), ("NPV", "순현재가"), ("IRR", "내부 수익률"), ("RATE", "이율")])]
        choose("함수", nil, sets.map { s in (s.0, { self.choose(s.0, nil, s.1.map { f, d in ("\(f)  —  \(d)", {
            if ["TODAY", "NOW"].contains(f) { return self.insertFunction(f, close: true) }
            self.insertFunction(f, close: false)
        }) }) }) })
    }
    private func insertFunction(_ f: String, close: Bool) {
        if let m = editor?.model, m.plainText.hasPrefix("=") { m.insert("\(f)()") } else { cancelEditing(); beginEditing("=\(f)()") }
        if !close { editor?.model.moveHorizontal(forward: false, extend: false) }
        placeEditor(); refresh(); toast("칸을 누르거나 방향키로 골라 넣고 Enter")
    }
    func askName() {
        let a = area, q = CellRef.quoted(wb.sheets[grid.sheet].name) + "!" + CellRef.area(a.rows, a.cols, abs: true)
        ask("이름 붙이기", q, fields: [("이름", "", false)]) { v in self.act("이름 붙이기") { try self.wb.define(v[0].trimmingCharacters(in: .whitespaces), q, cursor: self.here) } }
    }
    func nameMenu() {
        choose("이름", nil, wb.names.map { n in ("\(n.name)   \(n.text)", { self.choose(n.name, n.text, [("이 자리로 가기", { self.goto(n.text) }), ("이름 지우기", { self.act("이름 지우기") { try self.wb.define(n.name, nil, cursor: self.here) } })]) }) })
    }
    func goto(_ ref: String) {
        var sheet = grid.sheet, box: (Int, Int, Int, Int)?
        _ = CellRef.map(ref) { s, r in if box == nil { if let s, let i = self.wb.sheets.firstIndex(where: { $0.name == s }) { sheet = i }; if let b = CellRef.box(r.text) { box = (b.r0, b.c0, b.r1, b.c1) } }; return nil }
        guard let b = box else { return toast("갈 수 없는 자리입니다") }
        if sheet != grid.sheet { go(sheet) }
        grid.select(rows: b.0...min(b.2, grid.rows), cols: b.1...min(b.3, grid.cols))
    }
    func toggleFormulas() { let on = !showsFormulas; act("수식 보이기") { try self.wb.setViewFlag(self.grid.sheet, "showFormulas", on, cursor: self.here) }; toast(on ? "수식을 보입니다" : "값을 보입니다") }
    var showsFormulas: Bool { wb.viewFlag(grid.sheet, "showFormulas") }

    // MARK: 데이터

    /// 자료 범위에서 맨 아래의 합계 줄(위 칸들을 더하는 수식이 든 줄)은 뺀다. 같이 정렬하면 수식이 깨진다.
    var listArea: Area {
        let a = dataArea; guard area.rows.count * area.cols.count == 1 else { return a }
        var last = a.rows.upperBound
        func total(_ r: Int) -> Bool {
            a.cols.contains { c in
                guard let t = try? wb.editText(grid.sheet, r, c).uppercased(), t.hasPrefix("="), t.contains(":"), let p = t.firstIndex(of: "(") else { return false }
                let col = CellRef.letters(c)
                return ["SUM", "SUBTOTAL", "AVERAGE", "COUNT", "COUNTA", "MAX", "MIN", "AGGREGATE"].contains(String(t[t.index(after: t.startIndex)..<p])) && t.contains(":\(col)\(r - 1)")
            }
        }
        while last > a.rows.lowerBound + 1, last != grid.cursor.row, total(last) { last -= 1 }
        return Area(rows: a.rows.lowerBound...last, cols: a.cols)
    }
    func quickSort(_ desc: Bool) {
        let a = listArea, c = grid.cursor.col, h = wb.looksLikeHeader(grid.sheet, a, value)
        guard a.cols.contains(c), a.rows.count > 1 else { return toast("정렬할 자료 안의 칸을 고르십시오") }
        act("정렬") { try self.wb.sort(self.grid.sheet, a, by: [(c, desc)], header: h, self.value, cursor: self.here) }
        toast("\(CellRef.area(a.rows, a.cols)) 를 \(CellRef.letters(c))열 \(desc ? "내림차순" : "오름차순")으로" + (h ? " (첫 줄은 제목)" : ""))
    }
    private func columns(_ a: Area, _ h: Bool) -> [(Int, String)] { a.cols.map { c in (c, h ? "\(CellRef.letters(c)) · \(shown(a.rows.lowerBound, c))" : "\(CellRef.letters(c))열") } }
    func sortBy() {
        let a = listArea, h = wb.looksLikeHeader(grid.sheet, a, value), cols = columns(a, h)
        func next(_ keys: [(col: Int, desc: Bool)]) {
            let done: [(String, () -> Void)] = keys.isEmpty ? [] : [("이대로 정렬 (\(keys.count)개 기준)", { self.act("정렬") { try self.wb.sort(self.grid.sheet, a, by: keys, header: h, self.value, cursor: self.here) } })]
            choose(keys.isEmpty ? "첫째 기준" : "다음 기준", CellRef.area(a.rows, a.cols) + (h ? "  (첫 줄은 제목)" : ""), done + cols.filter { c in !keys.contains { $0.col == c.0 } }.prefix(20).map { c, t in (t, { self.choose(t, nil, [("오름차순", { next(keys + [(c, false)]) }), ("내림차순", { next(keys + [(c, true)]) })]) }) })
        }
        next([])
    }
    func sortMenu() {
        let has = wb.filterArea(grid.sheet) != nil
        choose("정렬·필터", nil, [("\(CellRef.letters(grid.cursor.col))열 오름차순", { self.quickSort(false) }), ("\(CellRef.letters(grid.cursor.col))열 내림차순", { self.quickSort(true) }), ("여러 기준으로 정렬", { self.sortBy() }), (has ? "필터 풀기" : "필터 걸기", { self.toggleFilter() })] + (has ? [("이 열에서 골라 보기", { self.filterMenu() })] : []))
    }
    func toggleFilter() {
        let on = wb.filterArea(grid.sheet) == nil, a = listArea
        if on, a.rows.count < 2 { return toast("제목과 자료가 든 칸을 고르십시오") }
        act("필터") { try self.wb.setFilter(self.grid.sheet, on ? a : nil, cursor: self.here) }
        toast(on ? "필터를 걸었습니다. ‘이 열에서 골라 보기’로 고릅니다" : "필터를 풀었습니다")
    }
    func filterMenu() {
        let s = grid.sheet, c = grid.cursor.col
        guard let a = wb.filterArea(s), a.cols.contains(c) else { return toast("필터가 걸린 열의 칸을 고르십시오") }
        var rules = wb.filterRules(s)
        let rows = Array(a.rows.dropFirst())
        func pass(_ r: Int, _ rules: [Int: Workbook.Rule]) -> Bool {
            rules.allSatisfy { k, rule in
                switch rule {
                case .values(let v): return v.contains(shown(r, k))
                case .custom(let op, let x):
                    let t = shown(r, k)
                    if case .number(let d) = value(r, k), let y = Double(x) {
                        switch op { case "greaterThan": return d > y; case "greaterThanOrEqual": return d >= y; case "lessThan": return d < y; case "lessThanOrEqual": return d <= y; case "notEqual": return d != y; default: return d == y }
                    }
                    let core = x.trimmingCharacters(in: CharacterSet(charactersIn: "*")), hit = x.hasPrefix("*") && x.hasSuffix("*") ? t.localizedCaseInsensitiveContains(core) : t.caseInsensitiveCompare(x) == .orderedSame
                    return op == "notEqual" ? !hit : hit
                }
            }
        }
        func apply(_ rule: Workbook.Rule?) {
            rules[c] = rule
            let final = rules, ok = Set(rows.filter { pass($0, final) })
            act("필터") { try self.wb.applyFilter(s, col: c, rule, shows: { ok.contains($0) }, cursor: self.here) }
            toast("\(rows.count)줄 가운데 \(ok.count)줄")
        }
        var seen = Set<String>(), vals: [String] = []
        for r in rows.prefix(50_000) { let t = shown(r, c); if seen.insert(t).inserted { vals.append(t) } }
        vals.sort { $0.localizedStandardCompare($1) == .orderedAscending }
        let title = "\(CellRef.letters(c))열 — \(shown(a.rows.lowerBound, c))"
        func pickValues(_ on: Set<String>) {
            choose(title, "\(on.count)개 고름. 눌러서 넣고 뺍니다.", [("이대로 보기", { on.isEmpty ? self.toast("하나 이상 고르십시오") : apply(on.count == vals.count ? nil : .values(on)) })] + vals.prefix(40).map { v in ((on.contains(v) ? "✓ " : "　 ") + (v.isEmpty ? "(빈 칸)" : v), { var n = on; if n.contains(v) { n.remove(v) } else { n.insert(v) }; pickValues(n) }) } + (vals.count > 40 ? [("값이 \(vals.count)가지입니다 — 글로 찾기", { self.ask("든 글", fields: [("글", "", false)]) { apply(.custom("equal", "*\($0[0])*")) } })] : []))
        }
        func num(_ t: String, _ op: String) -> (String, () -> Void) { (t, { self.ask(t, fields: [("값", "", false)]) { v in if !v[0].isEmpty { apply(.custom(op, v[0])) } } }) }
        choose(title, nil, [("값 하나만 보기", { self.choose(title, nil, vals.prefix(40).map { v in (v.isEmpty ? "(빈 칸)" : v, { apply(.values([v])) }) }) }), ("여러 값 고르기", { var on = Set(vals); if case .values(let v)? = rules[c] { on = v }; pickValues(on) }), ("이 글이 든 것", { self.ask("이 글이 든 것", fields: [("글", "", false)]) { v in if !v[0].isEmpty { apply(.custom("equal", "*\(v[0])*")) } } }),
                            num("이 값보다 큰 것", "greaterThan"), num("이 값보다 작은 것", "lessThan"), num("이 값이 아닌 것", "notEqual"), ("이 열 모두 보기", { apply(nil) })])
    }
    func dedupe() {
        let a = dataArea, h = wb.looksLikeHeader(grid.sheet, a, value); var n = 0
        act("중복 지우기") { n = try self.wb.dedupe(self.grid.sheet, a, header: h, self.shown, cursor: self.here) }
        toast(n == 0 ? "똑같은 줄이 없습니다" : "\(n)줄을 지웠습니다")
    }
    func splitMenu() {
        let c = grid.selection.cols.lowerBound, a = area, rows = a.rows.count > 1 ? a.rows.lowerBound...min(a.rows.upperBound, max(a.rows.lowerBound, grid.lastUsed.row)) : 1...max(1, grid.lastUsed.row)
        func go(_ s: String) { var n = 0; act("글 나누기") { n = try self.wb.splitText(self.grid.sheet, rows: rows, col: c, by: s, cursor: self.here) }; toast(n > 0 ? "\(n)열로 나눴습니다" : "나눌 글이 없습니다") }
        choose("\(CellRef.letters(c))열의 글을 무엇으로 나눌까요?", "나눈 글은 오른쪽 칸에 덮어씁니다.", [("쉼표 ,", { go(",") }), ("빈칸", { go(" ") }), ("탭", { go("\t") }), ("세미콜론 ;", { go(";") }), ("빗금 /", { go("/") }), ("직접 적기", { self.ask("나누는 글자", fields: [("글자", "", false)]) { v in if !v[0].isEmpty { go(v[0]) } } })])
    }
    func validationMenu() {
        let a = area, s = grid.sheet
        choose("입력 제한", CellRef.area(a.rows, a.cols), [("목록에서 고르게", { self.ask("목록", "쉼표로 나눠 적거나 =A1:A9 처럼 범위를 적습니다.", fields: [("예, 아니오", "", false)]) { v in if !v[0].isEmpty { self.act("입력 제한") { try self.wb.validate(s, a, list: v[0], cursor: self.here) } } } }),
            ("숫자 범위", { self.ask("숫자 범위", fields: [("가장 작은 값", "0", false), ("가장 큰 값", "100", false)]) { v in if let x = Double(v[0]), let y = Double(v[1]), x <= y { self.act("입력 제한") { try self.wb.validate(s, a, range: (x, y), cursor: self.here) } } else { self.message("숫자를 확인해 주십시오") } } }), ("제한 풀기", { self.act("입력 제한") { try self.wb.validate(s, a, cursor: self.here) } })])
    }
    /// 목록이 걸린 칸이면 고르게 한다(Alt+↓ 또는 칸을 누름).
    func pickFromList() -> Bool {
        let m = master(grid.cursor), s = grid.sheet
        var l: [String]
        switch wb.validation(s, m.row, m.col) {
        case .list(let v)?: l = v
        case .listRef(let f)?:
            l = []; var home = s
            _ = CellRef.map(self.wb.names.first { $0.name == f }?.text ?? f) { sh, r in if let sh, let i = self.wb.sheets.firstIndex(where: { $0.name == sh }) { home = i }; if let b = CellRef.box(r.text) { for x in b.r0...min(b.r1, b.r0 + 500) { for y in b.c0...min(b.c1, b.c0 + 20) { if let i = self.grid.book.cellInfo(sheet: home, row: x, col: y), i.kind != 0 { l.append(sheetString(i.display_text)) } } } }; return nil }
        default: return false
        }
        guard !l.isEmpty else { return false }
        choose(CellRef.name(m.row, m.col), nil, l.prefix(60).map { v in (v, { self.put([.init(row: m.row, col: m.col, text: v, style: nil)]) }) })
        return true
    }
    /// 제한에 어긋난 값이면 까닭을 준다.
    func refuses(_ r: Int, _ c: Int, _ t: String) -> String? {
        guard !t.isEmpty, !t.hasPrefix("="), let k = wb.validation(grid.sheet, r, c) else { return nil }
        switch k {
        case .list(let l): return l.contains { $0.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(t.trimmingCharacters(in: .whitespaces)) == .orderedSame } ? nil : "이 칸에는 다음 가운데 하나만 넣을 수 있습니다: " + l.joined(separator: ", ")
        case .number(let a, let b): if case .number(let d, _) = Workbook.interpret(t), d >= a, d <= b { return nil }; return "이 칸에는 \(Workbook.trim(a)) 에서 \(Workbook.trim(b)) 사이의 숫자만 넣을 수 있습니다"
        case .listRef: return nil
        }
    }
    func conditionMenu() {
        let a = area, s = grid.sheet
        func add(_ c: Workbook.Cond, _ k: (UInt32, UInt32) = (0x9C0006, 0xFFC7CE)) { act("조건부 서식") { try self.wb.addCondition(s, a, c, color: (k.0, k.1), cursor: self.here) } }
        func tint(_ f: @escaping ((UInt32, UInt32)) -> Void) { choose("무슨 색으로 보일까요?", nil, [("빨강", (0x9C0006, 0xFFC7CE)), ("노랑", (0x9C5700, 0xFFEB9C)), ("초록", (0x006100, 0xC6EFCE)), ("파랑", (0x1F3864, 0xBDD7EE))].map { t, k in (t, { f((UInt32(k.0), UInt32(k.1))) }) }) }
        func ask1(_ t: String, _ f: @escaping (String) -> Workbook.Cond) -> (String, () -> Void) { (t, { self.ask(t, fields: [("값", "", false)]) { v in if !v[0].isEmpty { tint { add(f(v[0]), $0) } } } }) }
        choose("조건부 서식", CellRef.area(a.rows, a.cols), [ask1("이 값보다 크면") { .compare("greaterThan", $0) }, ask1("이 값보다 작으면") { .compare("lessThan", $0) }, ask1("이 값과 같으면") { .compare("equal", $0) }, ask1("이 글이 들어 있으면") { .contains($0) },
            ("겹치는 값", { tint { add(.duplicate, $0) } }), ("위에서 10개", { tint { add(.top(10, bottom: false), $0) } }), ("아래에서 10개", { tint { add(.top(10, bottom: true), $0) } }), ("평균보다 큰 값", { tint { add(.average(above: true), $0) } }),
            ("막대로 보기", { add(.bar(0x638EC6)) }), ("색 띠(빨강–노랑–초록)", { add(.scale([0xF8696B, 0xFFEB84, 0x63BE7B])) }), ("색 띠(흰색–파랑)", { add(.scale([0xFFFFFF, 0x5B9BD5])) }), ("화살표 아이콘", { add(.icons("3Arrows")) }), ("신호등 아이콘", { add(.icons("3TrafficLights1")) })])
    }
    func clearConditions() {
        let a = area, s = grid.sheet
        func go(_ x: Area?) { var n = 0; act("조건부 서식 지우기") { n = try self.wb.clearConditions(s, x, cursor: self.here) }; toast("규칙 \(n)개를 지웠습니다") }
        choose("조건부 서식 지우기", nil, [("고른 칸의 것", { go(a) }), ("이 시트 모두", { go(nil) })])
    }

    // MARK: 삽입

    func tableMenu() {
        let m = grid.cursor, s = grid.sheet
        if let t = wb.table(at: m.row, m.col, sheet: s) { return choose("표 ‘\(t.name)’", CellRef.area(t.area.rows, t.area.cols), [("표 풀기(내용은 남김)", { self.act("표 풀기") { try self.wb.dropTable(s, part: t.part, cursor: self.here) } })]) }
        let a = dataArea
        choose("표로 만들기", CellRef.area(a.rows, a.cols) + "  ·  첫 줄이 제목이 됩니다", [("파랑", "TableStyleMedium2"), ("주황", "TableStyleMedium3"), ("회색", "TableStyleMedium4"), ("노랑", "TableStyleMedium5"), ("초록", "TableStyleMedium7"), ("옅은 파랑", "TableStyleLight9"), ("줄만", "TableStyleLight1")].map { t, v in (t, { self.act("표로 만들기") { try self.wb.makeTable(s, a, style: v, cursor: self.here) } }) })
    }
    func askLink() {
        let m = master(grid.cursor), s = grid.sheet, now = wb.link(s, m.row, m.col) ?? ""
        ask("링크", "https://… 주소, 메일 주소, 또는 #시트1!A1 처럼 이 문서 안의 자리. 비우면 지웁니다.", fields: [("주소", now, false), ("보일 글", raw(m), false)]) { v in
            var t = v[0].trimmingCharacters(in: .whitespaces)
            if t == now, v[1] == self.raw(m) { return }
            if !t.isEmpty, !t.hasPrefix("#"), !t.contains(":") { t = t.contains("@") ? "mailto:" + t : "https://" + t }
            self.act("링크") {
                try self.wb.setLink(s, m.row, m.col, t, cursor: self.here)
                let text = v[1].isEmpty ? t : v[1]
                if text != self.raw(m), !t.isEmpty { try self.wb.paste(s, [.init(row: m.row, col: m.col, text: text, style: nil)], cursor: self.here) }
                if !t.isEmpty { try self.wb.format(s, rows: m.row...m.row, cols: m.col...m.col, CellPatch(underline: true, color: .some(0x0563C1)), cursor: self.here) }
            }
        }
    }
    func chartMenu() {
        let a = dataArea
        guard a.rows.count > 1 || a.cols.count > 1 else { return toast("차트로 만들 자료를 고르십시오") }
        choose("차트 만들기", CellRef.area(a.rows, a.cols), ChartSpec.Kind.allCases.map { k in (k.title, { self.makeChart(a, k) }) })
    }
    private func makeChart(_ a: Area, _ k: ChartSpec.Kind) {
        // 숫자가 아닌 첫 줄 = 계열 이름, 숫자가 아닌 첫 열 = 항목.
        let q = CellRef.quoted(wb.sheets[grid.sheet].name) + "!"
        func isNum(_ r: Int, _ c: Int) -> Bool { if case .number = value(r, c) { return true }; return false }
        let head = a.rows.count > 1 && !a.cols.dropFirst().contains { isNum(a.rows.lowerBound, $0) } && !(a.cols.count == 1 && isNum(a.rows.lowerBound, a.cols.lowerBound))
        let side = a.cols.count > 1 && !(a.rows.lowerBound + (head ? 1 : 0)...a.rows.upperBound).allSatisfy { isNum($0, a.cols.lowerBound) } || (k == .scatter && a.cols.count > 1)
        let rows = a.rows.lowerBound + (head ? 1 : 0)...a.rows.upperBound, cols = a.cols.lowerBound + (side ? 1 : 0)...a.cols.upperBound
        let across = rows.count < cols.count && cols.count > 6         // 가로로 긴 자료는 줄이 계열
        func num(_ r: Int, _ c: Int) -> Double? { if case .number(let d) = value(r, c) { return d }; return nil }
        var s = ChartSpec(); s.kind = k; s.legend = k.round || (across ? rows.count : cols.count) > 1
        func ref(_ r: ClosedRange<Int>, _ c: ClosedRange<Int>) -> String { q + CellRef.area(r, c, abs: true) }
        let hr = a.rows.lowerBound, hc = a.cols.lowerBound
        if across {
            if head { s.categories = cols.map { shown(hr, $0) }; s.categoryRef = ref(hr...hr, cols) }
            s.series = rows.prefix(30).map { r in .init(name: side ? shown(r, hc) : "", nameRef: side ? ref(r...r, hc...hc) : nil, values: cols.map { num(r, $0) }, ref: ref(r...r, cols)) }
        } else {
            if side { s.categories = rows.map { shown($0, hc) }; s.categoryRef = ref(rows, hc...hc) }
            // 글만 든 열(지역 이름 같은 것)은 계열로 치지 않는다.
            let good = cols.filter { c in rows.contains { isNum($0, c) } }
            s.series = (good.isEmpty ? Array(cols) : good).prefix(30).map { c in .init(name: head ? shown(hr, c) : "", nameRef: head ? ref(hr...hr, c...c) : nil, values: rows.map { num($0, c) }, ref: ref(rows, c...c)) }
        }
        if !k.round { s.legend = s.series.count > 1 }
        s.title = s.series.count == 1 || k.round ? s.series.first?.name ?? "" : ""
        let o = grid.origin
        act("차트 만들기", then: { self.selectObject(self.objects.count - 1) }) { try self.wb.addChart(self.grid.sheet, s, (x: Double(o.x) + 12, y: Double(o.y) + 4, w: 380, h: 230), self.grid.axes, cursor: self.here) }
    }
    func addPicture() {
        pickPicture { d, e, size, n in
            let k = min(1, 320 / max(size.width, 1), 260 / max(size.height, 1)), o = self.grid.rect(self.grid.cursor, self.grid.cursor), p = self.grid.sheetPoint(CGPoint(x: o.minX, y: o.minY))
            self.act("그림 넣기", then: { self.selectObject(self.objects.count - 1) }) { try self.wb.addPicture(self.grid.sheet, d, ext: e, name: n, (x: Double(p.x), y: Double(p.y), w: Double(size.width * k), h: Double(size.height * k)), self.grid.axes, cursor: self.here) }
        }
    }
    func askShape(_ kind: String) {
        let o = grid.rect(grid.cursor, grid.cursor), p = grid.sheetPoint(CGPoint(x: o.minX, y: o.minY)), box = kind == "textBox"
        let go = { (t: String) in self.act(box ? "글상자" : "도형", then: { self.selectObject(self.objects.count - 1) }) { try self.wb.addShape(self.grid.sheet, kind, text: t, (x: Double(p.x), y: Double(p.y), w: 140, h: box ? 50 : 70), self.grid.axes, cursor: self.here) } }
        ask(box ? "글상자의 글" : "도형 안의 글(비워도 됩니다)", fields: [("글", "", false)]) { go($0[0]) }
    }
    func shapeMenu() { choose("도형", nil, [("사각형", "rect"), ("둥근 사각형", "roundRect"), ("타원", "ellipse"), ("삼각형", "triangle"), ("마름모", "diamond"), ("오른쪽 화살표", "rightArrow"), ("아래 화살표", "downArrow"), ("별", "star5"), ("말풍선", "wedgeRoundRectCallout"), ("구름", "cloud")].map { t, v in (t, { self.askShape(v) }) }) }

    // MARK: 개체

    var objects: [SheetObject] { wb.objects(grid.sheet, grid.axes) }
    func selectObject(_ i: Int) {
        let l = objects
        guard l.indices.contains(i) else { picked = nil; grid.object = nil; return refresh() }
        picked = i; let o = l[i]; grid.object = CGRect(x: o.x, y: o.y, width: o.w, height: o.h)
        toast("방향키 = 옮기기 · Alt+방향키 = 크기 · Enter = 고치기 · Delete = 지우기 · Esc = 끝"); refresh()
    }
    private func title(_ o: SheetObject) -> String { switch o.kind { case .chart(let p): return "차트" + (wb.chart(p).map { $0.title.isEmpty ? "" : " ‘\($0.title)’" } ?? ""); case .picture: return "그림"; case .shape: return o.text.isEmpty ? "도형" : "글상자 ‘\(o.text.prefix(20))’"; case .other: return "개체" } }
    func objectMenu() {
        if let i = picked, objects.indices.contains(i) { return editObject(i) }
        choose("개체", nil, objects.enumerated().map { i, o in (title(o), { self.selectObject(i) }) })
    }
    func editObject(_ i: Int) {
        let o = objects[i], s = grid.sheet
        var l: [(String, () -> Void)] = []
        if case .chart(let p) = o.kind, let c = wb.chart(p) {
            func set(_ f: (inout ChartSpec) -> Void) { var n = c; f(&n); act("차트 고치기", then: { self.selectObject(i) }) { try self.wb.setChart(p, n, cursor: self.here) } }
            l = [("종류 바꾸기", { self.choose("차트 종류", nil, ChartSpec.Kind.allCases.map { k in ((k == c.kind ? "✓ " : "") + k.title, { set { $0.kind = k } }) }) }), ("제목", { self.ask("차트 제목", "비우면 제목이 없어집니다.", fields: [("제목", c.title, false)]) { v in set { $0.title = v[0] } } }),
                 (c.legend ? "범례 감추기" : "범례 보이기", { set { $0.legend.toggle() } }), (c.labels ? "값 표시 감추기" : "값 표시 보이기", { set { $0.labels.toggle() } })]
        }
        if o.kind == .shape { l.append(("글 고치기", { self.ask("글", fields: [("글", o.text.replacingOccurrences(of: "\n", with: " "), false)]) { v in self.act("글 고치기", then: { self.selectObject(i) }) { try self.wb.objectText(s, o.index, v[0], cursor: self.here) } } })) }
        l += [("크게", { self.reshape(i, 0, 0, o.w * 0.15, o.h * 0.15) }), ("작게", { self.reshape(i, 0, 0, -o.w * 0.13, -o.h * 0.13) }),
              ("크기 적기", { self.ask("크기(pt)", fields: [("너비", Workbook.trim(o.w.rounded()), false), ("높이", Workbook.trim(o.h.rounded()), false)]) { v in if let w = Double(v[0]), let h = Double(v[1]), w > 3, h > 3 { self.reshape(i, 0, 0, w - o.w, h - o.h) } } }),
              ("지우기", { self.removeObject() })]
        choose(title(o), nil, l)
    }
    func reshape(_ i: Int, _ dx: Double, _ dy: Double, _ dw: Double, _ dh: Double) {
        let o = objects[i], s = grid.sheet
        act("개체 옮기기", then: { self.selectObject(i) }) { try self.wb.placeObject(s, o.index, (x: o.x + dx, y: o.y + dy, w: max(8, o.w + dw), h: max(8, o.h + dh)), self.grid.axes, cursor: self.here) }
    }
    func removeObject() { guard let i = picked, objects.indices.contains(i) else { return }; let k = objects[i].index; act("개체 지우기") { try self.wb.removeObject(self.grid.sheet, k, cursor: self.here) } }
    func object(at p: CGPoint) -> Int? { objects.lastIndex { CGRect(x: $0.x, y: $0.y, width: $0.w, height: $0.h).contains(p) } }
    /// 개체를 고른 동안의 키. 처리했으면 true.
    func objectKey(_ code: Int, _ m: UIKeyModifierFlags) -> Bool {
        guard let i = picked else { return false }
        let k = HIDKey.self, step = m.contains(.shift) ? 1.0 : 8.0, alt = m.contains(.alternate)
        switch code {
        case k.up: alt ? reshape(i, 0, 0, 0, -step) : reshape(i, 0, -step, 0, 0)
        case k.down: alt ? reshape(i, 0, 0, 0, step) : reshape(i, 0, step, 0, 0)
        case k.left: alt ? reshape(i, 0, 0, -step, 0) : reshape(i, -step, 0, 0, 0)
        case k.right: alt ? reshape(i, 0, 0, step, 0) : reshape(i, step, 0, 0, 0)
        case k.returnKey, k.keypadEnter, k.f2: editObject(i)
        case k.backspace, k.deleteForward: removeObject()
        case k.tab: selectObject((i + (m.contains(.shift) ? -1 : 1) + objects.count) % max(1, objects.count))
        default: return false
        }
        return true
    }

    // MARK: 쪽

    func marginMenu() {
        let s = grid.sheet
        func set(_ l: String, _ t: String) { act("여백") { try self.wb.margins(s, ["left": l, "right": l, "top": t, "bottom": t], cursor: self.here) } }
        choose("여백", nil, [("보통", { set("0.7", "0.75") }), ("좁게", { set("0.25", "0.75") }), ("넓게", { set("1", "1") }), ("직접 적기(mm)", {
            let p = self.wb.printSetup(s); func mm(_ d: Double) -> String { Workbook.trim((d / 72 * 25.4).rounded()) }
            self.ask("여백(mm)", "왼쪽 · 오른쪽 · 위 · 아래", fields: [("왼쪽", mm(p.left), false), ("오른쪽", mm(p.right), false), ("위", mm(p.top), false), ("아래", mm(p.bottom), false)]) { v in
                let n = v.compactMap(Double.init); guard n.count == 4, n.allSatisfy({ (0...120).contains($0) }) else { return self.message("숫자로 적어 주십시오") }
                self.act("여백") { try self.wb.margins(s, Dictionary(uniqueKeysWithValues: zip(["left", "right", "top", "bottom"], n.map { String(format: "%.3f", $0 / 25.4) })), cursor: self.here) }
            }
        })])
    }
    func askHeaderFooter() {
        let s = grid.sheet, now = wb.headerFooter(s)
        choose("머리글·바닥글", "지금: \(now.header.isEmpty ? "머리글 없음" : now.header) / \(now.footer.isEmpty ? "바닥글 없음" : now.footer)", [
            ("아래 가운데에 쪽 번호", { self.act("바닥글") { try self.wb.setHeaderFooter(s, header: now.header, footer: "&C&P / &N", cursor: self.here) } }),
            ("직접 적기", { self.ask("머리글·바닥글", "&P 쪽 번호 · &N 전체 쪽 · &D 날짜 · &A 시트 이름 · &F 파일 이름. &L &C &R 로 자리를 정합니다.", fields: [("머리글", now.header, false), ("바닥글", now.footer, false)]) { v in self.act("머리글") { try self.wb.setHeaderFooter(s, header: v[0], footer: v[1], cursor: self.here) } } }),
            ("모두 없애기", { self.act("머리글") { try self.wb.setHeaderFooter(s, header: "", footer: "", cursor: self.here) } })])
    }
}
