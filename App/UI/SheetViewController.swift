import UIKit

/// 계산 편집 화면 — 위에 입력줄, 가운데 모눈, 아래 시트 이름표.
final class SheetViewController: EditorViewController {
    let wb: Workbook
    let grid: GridView
    let tabs = SheetTabs(frame: .zero)
    let line = UIView(), addr = UILabel(), content = UILabel()
    var editor: (view: FlowView, model: TextEditorModel, cell: GridView.Cell, fresh: Bool)?
    var box = UIView()
    var generation = 0
    var lastFind = ""
    var brushStyle: [[String]]?
    /// 엔진이 아직 고친 내용을 읽는 중인가.
    var settled = 0
    var busy: Bool { settled != generation }
    /// 고른 개체(그림·차트)의 번호.
    var picked: Int?
    private var drag: (index: Int, from: CGPoint)?
    var lastObjectTap = 0.0
    var clip: (cells: [[Workbook.Clip]], cut: Bool, sheet: Int)?
    var clipText: String?
    /// 3m 거리에서 읽히는 크기(2.75)를 100% 로 친다.
    static let steps: [CGFloat] = [1, 1.3, 1.6, 2, 2.35, 2.75, 3.25, 3.9, 4.6]
    var zoomStep = 5

    override var commands: [CommandGroup] { sheetCommands }
    override var exports: [(title: String, ext: String, make: () throws -> Data)] { sheetExports }
    override var docInfo: DocInfo? { get { sheetInfo } set { sheetInfo = newValue } }
    override var inspections: [(title: String, count: Int, clear: () -> Void)] { sheetInspections }

    override var wantsF4: Bool { editor.map { $0.model.plainText.hasPrefix("=") } ?? false }
    /// 수식에서 글자 자리의 참조를 A1 → $A$1 → A$1 → $A1 로 돌린다.
    func cycleAbsolute() {
        guard let m = editor?.model else { return }
        let t = m.plainText as NSString, at = m.focus.offset
        let r = try! NSRegularExpression(pattern: "(?<![A-Za-z0-9_.])\\$?[A-Za-z]{1,3}\\$?[0-9]{1,7}(?![A-Za-z0-9_(])")
        guard let k = r.matches(in: t as String, range: NSRange(location: 0, length: t.length)).last(where: { $0.range.location <= at && at <= NSMaxRange($0.range) }) else { return }
        let old = t.substring(with: k.range), bare = old.replacingOccurrences(of: "$", with: ""), c = bare.prefix { $0.isLetter }.uppercased(), n = bare.dropFirst(c.count)
        let list = ["\(c)\(n)", "$\(c)$\(n)", "\(c)$\(n)", "$\(c)\(n)"], new = list[((list.firstIndex(of: old.uppercased()) ?? 0) + 1) % 4]
        func pos(_ o: Int) -> Pos { var p = m.focus; p.offset = o; return p }
        m.setSelection(anchor: pos(k.range.location), focus: pos(NSMaxRange(k.range))); m.insert(new); placeEditor(); refresh()
    }
    override var testBusy: Bool { busy }
    /// "B2", "B2:D5", "둘째 시트!A1"
    override func testGo(_ p: String) -> Bool {
        let k = p.components(separatedBy: "!")
        if k.count == 2 { guard let i = wb.sheets.firstIndex(where: { $0.name == k[0] }) else { return false }; go(i) }
        guard let b = CellRef.box(k.last!) else { return false }
        picked = nil; grid.object = nil
        b.r0 == b.r1 && b.c0 == b.c1 ? grid.select(.init(row: b.r0, col: b.c0)) : grid.select(rows: b.r0...b.r1, cols: b.c0...b.c1)
        return true
    }
    override func testValue(_ p: String) -> String? { CellRef.box(p.components(separatedBy: "!").last!).map { shown($0.r0, $0.c0) } }

    init(wb: Workbook, book: SheetBook, ref: DocumentRef) {
        self.wb = wb; grid = GridView(book: book)
        super.init(ref: ref)
    }
    required init?(coder: NSCoder) { fatalError("쓰지 않음") }

    override func viewDidLoad() {
        super.viewDidLoad()
        line.backgroundColor = Theme.panel
        addr.font = Theme.font(24, .heavy); addr.textColor = Theme.ink; addr.backgroundColor = Theme.accent; addr.textAlignment = .center; addr.adjustsFontSizeToFitWidth = true
        content.font = Theme.font(24, .semibold); content.textColor = Theme.text; content.lineBreakMode = .byTruncatingTail
        for v in [grid, line, tabs] as [UIView] { v.translatesAutoresizingMaskIntoConstraints = false; stage.addSubview(v) }
        for v in [addr, content] { v.translatesAutoresizingMaskIntoConstraints = false; line.addSubview(v) }
        NSLayoutConstraint.activate([
            line.topAnchor.constraint(equalTo: stage.topAnchor), line.leadingAnchor.constraint(equalTo: stage.leadingAnchor), line.trailingAnchor.constraint(equalTo: stage.trailingAnchor), line.heightAnchor.constraint(equalToConstant: 42),
            addr.leadingAnchor.constraint(equalTo: line.leadingAnchor, constant: 40), addr.widthAnchor.constraint(equalToConstant: 150), addr.topAnchor.constraint(equalTo: line.topAnchor, constant: 4), addr.bottomAnchor.constraint(equalTo: line.bottomAnchor, constant: -4),
            content.leadingAnchor.constraint(equalTo: addr.trailingAnchor, constant: 18), content.trailingAnchor.constraint(equalTo: line.trailingAnchor, constant: -40), content.centerYAnchor.constraint(equalTo: line.centerYAnchor),
            grid.topAnchor.constraint(equalTo: line.bottomAnchor), grid.leadingAnchor.constraint(equalTo: stage.leadingAnchor), grid.trailingAnchor.constraint(equalTo: stage.trailingAnchor), grid.bottomAnchor.constraint(equalTo: tabs.topAnchor),
            tabs.leadingAnchor.constraint(equalTo: stage.leadingAnchor), tabs.trailingAnchor.constraint(equalTo: stage.trailingAnchor), tabs.bottomAnchor.constraint(equalTo: stage.bottomAnchor), tabs.heightAnchor.constraint(equalToConstant: 40),
        ])
        grid.dark = UserDefaults.standard.bool(forKey: "sheet.dark")
        grid.onMove = { [weak self] in self?.placeEditor(); self?.refresh() }
        reloadTabs()
        go(tabs.tabs.first?.index ?? 0)
        DiagLog.info(.parse, "workbook", detail: "sheets=\(wb.sheets.count) shown=\(tabs.tabs.count) rows=\(grid.info.row_count) formulas=\(grid.info.formula_count)")
    }
    override var preferredFocusEnvironments: [UIFocusEnvironment] { inTools || inMemos ? super.preferredFocusEnvironments : [grid] }

    func reloadTabs() { tabs.tabs = wb.sheets.enumerated().filter { !$0.element.hidden && $0.offset < grid.book.sheetCount }.map { SheetTabs.Tab(index: $0.offset, name: $0.element.name, color: grid.book.sheetTabColor($0.offset)) }; tabs.active = grid.sheet }
    func go(_ i: Int) {
        guard i != grid.sheet || tabs.active != i || grid.info.row_count == 0 else { return }
        commitEditing()
        grid.pending = [:]
        grid.object = nil; picked = nil
        grid.show(sheet: i); tabs.active = i; showFormulasIfAsked(); markMemos(); refresh()
    }

    // MARK: 메모

    func markMemos() { grid.memoCells = wb.memos(grid.sheet).map { (.init(row: $0.row, col: $0.col), $0.threaded, $0.done) } }
    override func loadMemos() -> [MemoThread] { wb.memoThreads() }
    override func memosChanged(_ l: [MemoThread]) { markMemos() }
    override var memoHere: String? { let m = master(grid.cursor); return wb.memo(grid.sheet, m.row, m.col).map { wb.thread(grid.sheet, $0).id } }
    override var memoTarget: String? {
        let m = master(grid.cursor), v = raw(m)
        return CellRef.name(m.row, m.col) + (v.isEmpty ? " (빈 칸)" : "   " + v.prefix(80)) + (wb.memo(grid.sheet, m.row, m.col) == nil ? "" : "   —   이미 메모가 있어 답글로 이어집니다")
    }
    override func memoPin() -> () -> Void { let s = grid.sheet, c = grid.cursor; return { if self.grid.sheet != s { self.go(s) }; if self.grid.cursor != c { self.grid.select(c) } } }
    override func memoGo(_ id: String) {
        guard let p = Workbook.spot(id) else { return }
        if p.sheet != grid.sheet { go(p.sheet) }
        grid.select(.init(row: p.row, col: p.col))
    }
    override func memoAdd(_ text: String, author: String) throws { let m = master(grid.cursor); wb.addMemo(grid.sheet, m.row, m.col, text, author: author) }
    override func memoReply(_ thread: String, _ text: String, author: String) throws { if let p = Workbook.spot(thread) { wb.addMemo(p.sheet, p.row, p.col, text, author: author) } }
    override func memoEdit(_ thread: String, _ item: String, _ text: String) throws { if let p = Workbook.spot(thread) { wb.editMemo(p.sheet, p.row, p.col, item, text) } }
    override func memoDelete(_ thread: String, _ item: String) throws { if let p = Workbook.spot(thread) { wb.deleteMemo(p.sheet, p.row, p.col, item) } }
    override func memoResolve(_ thread: String, _ on: Bool) throws { if let p = Workbook.spot(thread) { wb.resolveMemo(p.sheet, p.row, p.col, on) } }

    func showFormulasIfAsked() { grid.formula = showsFormulas ? { [unowned self] r, c in let t = (try? self.wb.editText(self.grid.sheet, r, c)) ?? ""; return t.hasPrefix("=") ? t : nil } : nil }
    func nextSheet(_ d: Int) {
        guard let k = tabs.tabs.firstIndex(where: { $0.index == grid.sheet }) else { return }
        let n = tabs.tabs.count
        go(tabs.tabs[(k + d + n) % n].index)
    }
    var here: (Int, Int, Int) { (grid.sheet, grid.cursor.row, grid.cursor.col) }
    /// 합친 칸이면 왼쪽 위 칸.
    func master(_ c: GridView.Cell) -> GridView.Cell { grid.merge(c)?.0 ?? c }
    func raw(_ c: GridView.Cell) -> String { let m = master(c); return (try? wb.editText(grid.sheet, m.row, m.col)) ?? "" }

    // MARK: 상태

    override var statusText: String {
        let s = grid.selection, n = s.rows.count * s.cols.count
        guard n > 1, n <= 20_000, grid.cursor != grid.anchor else {
            guard let i = grid.book.cellInfo(sheet: grid.sheet, row: grid.cursor.row, col: grid.cursor.col) else { return "" }
            let v = sheetString(i.display_text)
            return v.isEmpty ? "빈 칸" : v
        }
        var sum = 0.0, nums = 0, any = 0
        for r in s.rows { for c in s.cols {
            guard let i = grid.book.cellInfo(sheet: grid.sheet, row: r, col: c), i.kind != 0 else { continue }
            any += 1
            if i.kind == 1 { sum += i.num_value; nums += 1 }
        } }
        guard nums > 0 else { return "\(s.rows.count)행 × \(s.cols.count)열   ·   채운 칸 \(any)" }
        func t(_ d: Double) -> String { let f = NumberFormatter(); f.numberStyle = .decimal; f.maximumFractionDigits = 4; return f.string(from: NSNumber(value: d)) ?? "\(d)" }
        return "합계 \(t(sum))   ·   평균 \(t(sum / Double(nums)))   ·   숫자 \(nums)칸"
    }
    override var statusRightText: String { (editor.map { ($0.model.hangulMode ? "가 한글" : "A 영문") + "   ·   입력 중" } ?? "") + "   \(Int((grid.zoom / 2.75 * 100).rounded()))%" }
    override func refresh() {
        super.refresh()
        let s = grid.selection
        addr.text = grid.cursor == grid.anchor ? CellRef.name(grid.cursor.row, grid.cursor.col) : "\(CellRef.name(s.rows.lowerBound, s.cols.lowerBound)):\(CellRef.name(s.rows.upperBound, s.cols.upperBound))"
        content.text = editor?.model.plainText ?? raw(grid.cursor)
        addr.accessibilityLabel = addr.text
    }

    // MARK: 엔진 다시 읽기

    /// 고친 문서를 엔진이 다시 읽게 한다(수식이 모두 다시 계산된다). 그동안은 친 글을 먼저 보여 준다.
    func recalc(_ typed: [String: String] = [:], then: (() -> Void)? = nil) {
        for (k, v) in typed { grid.pending[k] = v }
        generation += 1
        let mine = generation, t = CACurrentMediaTime()
        do {
            let data = try wb.serialized()
            Self.queue.async { [weak self] in
                guard let self, self.generation == mine else { return }
                let r = SheetEngine.open(data)
                DispatchQueue.main.async {
                    guard self.generation == mine else { return }
                    self.grid.pending = [:]; self.settled = mine
                    switch r {
                    case .success(let b): self.grid.swap(b); self.reloadTabs(); self.showFormulasIfAsked(); then?(); self.markMemos()
                        DiagLog.info(.edit, "recalc", detail: "ms=\(Int((CACurrentMediaTime() - t) * 1000)) bytes=\(data.count) rev=\(self.wb.revision)")
                    case .failure(let e): DiagLog.error(.edit, "recalc failed", error: e, detail: "rev=\(self.wb.revision)"); self.toast("다시 계산하지 못했습니다")
                    }
                    self.refresh()
                }
            }
        } catch { grid.pending = [:]; settled = mine; message("고친 내용을 옮기지 못했습니다", error.localizedDescription) }
        refresh()
    }
    static let queue = DispatchQueue(label: "sheet.engine", qos: .userInitiated)

    func put(_ cells: [Workbook.Clip]) {
        do {
            try wb.paste(grid.sheet, cells, cursor: here)
            recalc(cells.count <= 200 ? Dictionary(cells.map { (CellRef.name($0.row, $0.col), $0.text.hasPrefix("=") ? "…" : $0.text) }, uniquingKeysWith: { $1 }) : [:])
        } catch { message("고치지 못했습니다", error.localizedDescription) }
    }
    func paint(_ p: CellPatch) {
        commitEditing()
        let s = grid.selection
        do { try wb.format(grid.sheet, rows: s.rows, cols: s.cols, p, cursor: here); recalc() } catch { message("꾸미지 못했습니다", error.localizedDescription) }
    }
    func look() -> Workbook.Look { let m = master(grid.cursor); return wb.look(grid.sheet, m.row, m.col) }
    func history(_ undo: Bool) {
        if editor != nil { cancelEditing(); return }
        guard let (s, r, c) = undo ? wb.undo() : wb.redo() else { return }
        recalc { let n = min(s, self.grid.book.sheetCount - 1); if n != self.grid.sheet { self.grid.show(sheet: n); self.tabs.active = n }; self.grid.select(.init(row: r, col: c)) }
    }

    // MARK: 셀 입력

    func beginEditing(_ text: String?, cursorAtEnd: Bool = true) {
        guard editor == nil else { return }
        let cell = master(grid.cursor)
        if grid.cursor != cell { grid.select(cell) }
        let d = PlainDialect(size: 11 * Double(grid.zoom) / 2 * 1.05)
        let m = TextEditorModel(blocks: d.blocks(text ?? ""), dialect: d)
        let v = FlowView(model: m, geometry: .init(width: 200, height: nil, insets: UIEdgeInsets(top: 2, left: 4, bottom: 2, right: 4)), style: .box, labels: nil)
        v.zoom = 2
        box = UIView(); box.backgroundColor = .white; box.layer.borderColor = Theme.rgb(0x0E7A4E).cgColor; box.layer.borderWidth = 4
        box.addSubview(v); grid.addSubview(box)
        editor = (v, m, cell, text == nil)
        m.hangulMode = Self.hangul
        m.moveToDocumentEdge(end: cursorAtEnd, extend: false)
        v.onMove = { [weak self] in self?.placeEditor(); self?.refresh() }
        placeEditor(); refresh()
    }
    static var hangul = false
    var placing = false
    func placeEditor() {
        guard let e = editor, !placing else { return }
        placing = true; defer { placing = false }
        let r = grid.cursorRect
        // 글이 길면 오른쪽으로, 화면 끝에서는 아래로 자란다.
        let need = (e.model.plainText.components(separatedBy: "\n").map { ($0 as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: CGFloat(e.model.currentStyle.size) * 2)]).width }.max() ?? 0) + 60
        let w = min(max(r.width + 8, need), grid.bounds.width - r.minX - 10)
        if abs(e.view.geometry.width * 2 - w) > 1 { e.view.geometry.width = max(40, w / 2) }
        let h = max(r.height + 8, e.view.layout.size.height * 2 + 8)
        box.frame = CGRect(x: r.minX - 4, y: min(r.minY - 4, grid.bounds.height - h), width: w, height: h)
        e.view.frame = CGRect(x: 0, y: (h - e.view.layout.size.height * 2) / 2, width: w, height: e.view.layout.size.height * 2)
    }
    func closeEditor() {
        Self.hangul = editor?.model.hangulMode ?? Self.hangul
        box.removeFromSuperview(); editor = nil; grid.pointing = nil
    }
    func cancelEditing() { closeEditor(); refresh() }
    override func commitEditing() {
        guard let e = editor else { return }
        e.model.commit()
        let t = e.model.plainText
        closeEditor()
        if let no = refuses(e.cell.row, e.cell.col, t) { refresh(); return message("넣을 수 없는 값입니다", no) }
        if t != ((try? wb.editText(grid.sheet, e.cell.row, e.cell.col)) ?? "") { put([.init(row: e.cell.row, col: e.cell.col, text: t, style: nil)]) } else { refresh() }
    }
    /// 수식을 치는 중이고 지금 자리에 참조를 넣을 수 있는가(= ( , + - * / 뒤).
    var canPoint: Bool {
        guard let m = editor?.model, m.plainText.hasPrefix("=") else { return false }
        if grid.pointing != nil { return true }
        let t = m.plainText as NSString, o = min(m.focus.offset, t.length)
        return o > 0 && "=(,+-*/^&<>:;".contains(t.substring(with: NSRange(location: o - 1, length: 1)))
    }
    var pointed: Range<Int>?
    func point(_ a: GridView.Cell, _ b: GridView.Cell) {
        guard let m = editor?.model else { return }
        let lo = GridView.Cell(row: min(a.row, b.row), col: min(a.col, b.col)), hi = GridView.Cell(row: max(a.row, b.row), col: max(a.col, b.col))
        let s = CellRef.name(lo.row, lo.col) + (lo == hi ? "" : ":" + CellRef.name(hi.row, hi.col))
        m.commit()
        if grid.pointing != nil, let r = pointed { m.setSelection(anchor: Pos(path: [0], offset: r.lowerBound), focus: Pos(path: [0], offset: r.upperBound)) }
        let at = m.ordered.0.offset
        m.insert(s)
        pointed = at..<(at + s.utf16.count)
        grid.pointing = (a, b)
    }

    // MARK: 도구

    override var isDirty: Bool { wb.isDirty || (editor != nil && editor!.model.isDirty) }
    override var revision: Int { wb.revision }
    override func saveJob() -> () throws -> (data: Data, digest: String) {
        let made = Result { try wb.serialized() }, dirty = wb.revision != 0
        return {
            let base = try made.get(), want = try Workbook.digest(base)
            guard dirty else { return (base, want) }
            // 수식의 새 값을 엔진에서 받아 파일에도 적는다.
            let b = try SheetEngine.open(base).get()
            let w = try Workbook(data: base)
            let out = try w.serialized(value: { s, r, c in SheetEngine.value(b, s, r, c) }, force: true)
            return (out, want)
        }
    }
    override func digest(of data: Data) throws -> String { _ = try SheetEngine.open(data).get(); return try Workbook.digest(data) }
    override func saved(revision r: Int) { if r == wb.revision { wb.markSaved() } }

    override var tools: [Tool] {
        func w(_ f: @escaping (SheetViewController) -> Void) -> () -> Void { { [weak self] in self.map(f) } }
        func on(_ f: @escaping (SheetViewController) -> Bool) -> () -> Bool { { [weak self] in self.map(f) ?? false } }
        func align(_ v: String, _ i: String, _ t: String) -> Tool { Tool(id: v, icon: i, title: t, isOn: on { $0.look().align == v }, run: w { $0.paint(CellPatch(align: $0.look().align == v ? "" : v)) }) }
        return [
            allTool,
            Tool(id: "save", icon: "ic.fl.save", title: "저장", run: w { $0.save() }),
            Tool(id: "undo", icon: "ic.ed.undo", title: "되돌리기", isEnabled: on { $0.wb.canUndo }, run: w { $0.history(true) }),
            Tool(id: "redo", icon: "ic.ed.redo", title: "다시 하기", isEnabled: on { $0.wb.canRedo }, run: w { $0.history(false) }), .gap,
            Tool(id: "bold", icon: "ic.ch.bold", title: "굵게", isOn: on { $0.look().bold }, run: w { $0.paint(CellPatch(bold: !$0.look().bold)) }),
            Tool(id: "italic", icon: "ic.ch.italic", title: "기울임", isOn: on { $0.look().italic }, run: w { $0.paint(CellPatch(italic: !$0.look().italic)) }),
            Tool(id: "color", icon: "ic.ch.color", title: "글자 색", run: w { $0.pickColor(fill: false) }),
            Tool(id: "fill", icon: "ic.tb.fill", title: "칸 색", run: w { $0.pickColor(fill: true) }),
            Tool(id: "border", icon: "ic.tb.border", title: "테두리", run: w { $0.borderMenu() }),
            Tool(id: "merge", icon: "ic.tb.merge", title: "칸 합치기·나누기", run: w { $0.mergeCells() }),
            Tool(id: "wrap", icon: "ic.pa.linespace", title: "자동 줄 바꿈", isOn: on { $0.look().wrap }, run: w { $0.paint(CellPatch(wrap: !$0.look().wrap)) }), .gap,
            align("left", "ic.pa.alignl", "왼쪽 정렬"), align("center", "ic.pa.alignc", "가운데 정렬"), align("right", "ic.pa.alignr", "오른쪽 정렬"), .gap,
            Tool(id: "format", icon: "", title: "숫자 모양", glyph: "1,234", run: w { $0.pickFormat() }),
            Tool(id: "width", icon: "ic.tb.cellsize", title: "열 너비", run: w { $0.pickWidth() }),
            Tool(id: "rowcol", icon: "ic.tb.rowadd", title: "행·열 넣기와 지우기", run: w { $0.rowColMenu() }),
            Tool(id: "sort", icon: "ic.tb.sort", title: "정렬·필터", run: w { $0.sortMenu() }),
            Tool(id: "sum", icon: "ic.tb.sum", title: "합계 넣기", run: w { $0.autoSum() }), .gap,
        ] + memoTools + [.gap,
            Tool(id: "sheet", icon: "ic.fl.tabs", title: "시트 고르기", run: w { s in s.choose("시트", nil, s.tabs.tabs.map { t in (t.name, { s.go(t.index) }) }) }),
            Tool(id: "goto", icon: "ic.ed.goto", title: "주소로 가기", run: w { $0.askGoto() }),
            Tool(id: "find", icon: "ic.ed.find", title: "찾기·바꾸기", run: w { $0.askFind() }),
            Tool(id: "dark", icon: "ic.vw.night", title: "어두운 바탕", isOn: on { $0.grid.dark }, run: w { s in s.grid.dark.toggle(); UserDefaults.standard.set(s.grid.dark, forKey: "sheet.dark"); s.refresh() }),
            printTool,
            Tool(id: "close", icon: "ic.fl.close", title: "닫기", run: w { $0.askClose() }),
        ]
    }
    override func printSource() -> PrintSource? {
        guard !busy else { toast("계산이 끝난 뒤 인쇄해 주십시오"); return nil }
        let s = grid.selection
        return SheetPrint(book: grid.book, sheet: grid.sheet, sheets: tabs.tabs.map { ($0.index, wb.printSetup($0.index)) }, selection: grid.cursor == grid.anchor ? nil : .init(rows: s.rows, cols: s.cols), file: ref.name)
    }
    func pickColor(fill: Bool) { pickTint(fill ? "칸 색" : "글자 색", none: fill ? "채우지 않음" : "자동") { c in self.paint(fill ? CellPatch(fill: .some(c)) : CellPatch(color: .some(c))) } }
    func pickFormat() {
        let l: [(String, CellPatch.Fmt)] = [("일반", .general), ("1,234 쉼표", .comma), ("1,234.00 쉼표·소수", .code("#,##0.00")), ("₩1,234 원", .won), ("$1,234.00 달러", .code("[$$-409]#,##0.00")), ("-1,234 빨간 음수", .code("#,##0;[Red]-#,##0")), ("12% 백분율", .percent), ("12.34% 백분율·소수", .code("0.00%")),
                                            ("2026-12-28 날짜", .date), ("2026년 12월 28일", .code("yyyy\"년\" m\"월\" d\"일\"")), ("12월 28일 (월)", .code("m\"월\" d\"일\" (aaa)")), ("14:30 시간", .code("h:mm")), ("2026-12-28 14:30", .code("yyyy-mm-dd h:mm")), ("1.23E+04 지수", .code("0.00E+00")), ("1/4 분수", .code("# ?/?")), ("글자 그대로", .code("@")),
                                            ("소수 자리 늘리기", .moreDecimals), ("소수 자리 줄이기", .lessDecimals)]
        choose("숫자 모양", nil, l.map { f in (f.0, { self.paint(CellPatch(format: self.decimals(f.1))) }) } + [("직접 적기", { self.askFormat() })])
    }
    /// 모양이 ‘일반’인 칸은 지금 보이는 소수 자리에서 한 자리 늘리거나 줄인다(45.5 → 45.50).
    private func decimals(_ f: CellPatch.Fmt) -> CellPatch.Fmt {
        let m = master(grid.cursor), up = f == .moreDecimals
        guard up || f == .lessDecimals, wb.formatCode(Int(wb.style(grid.sheet, m.row, m.col)) ?? 0) == "General" else { return f }
        let t = shown(m.row, m.col), now = t.firstIndex(of: ".").map { t[t.index(after: $0)...].prefix { $0.isNumber }.count } ?? 0, n = max(0, min(15, now + (up ? 1 : -1)))
        return .code(n == 0 ? "0" : "0." + String(repeating: "0", count: n))
    }
    func askFormat() {
        let m = master(grid.cursor), now = wb.formatCode(Int(wb.style(grid.sheet, m.row, m.col)) ?? 0)
        ask("표시 형식", "엑셀의 ‘사용자 지정’과 같습니다. 예: #,##0\"원\"  ·  yyyy-mm-dd  ·  0.0%", fields: [("형식", now, false)]) { v in let t = v[0].trimmingCharacters(in: .whitespaces); if !t.isEmpty { self.paint(CellPatch(format: t.lowercased() == "general" ? .general : .code(t))) } }
    }
    func pickWidth() {
        commitEditing()
        let c = grid.cursor.col
        func set(_ w: Double) { do { try wb.setWidth(grid.sheet, c, w, cursor: here); recalc() } catch { message("바꾸지 못했습니다", error.localizedDescription) } }
        // 지금 너비(포인트)를 글자 수로: 한 글자 ≈ 5.25pt + 여백.
        let now = Double(grid.rect(.init(row: 1, col: c), .init(row: 1, col: c)).width / grid.zoom) / 5.25
        choose("\(CellRef.letters(c))열 너비", nil, [("내용에 맞추기", {
            var best = 0.0
            for r in 1...max(1, min(5000, Int(self.grid.info.row_count))) {
                guard let i = self.grid.book.cellInfo(sheet: self.grid.sheet, row: r, col: c), i.kind != 0, i.merge_start_col == i.merge_end_col || i.merge_end_col == 0 else { continue }
                best = max(best, sheetString(i.display_text).unicodeScalars.reduce(0) { $0 + ($1.value > 0x1100 ? 2.1 : 1.15) })
            }
            set(min(80, max(4, best + 2)))
        }), ("넓게", { set(now * 1.3 + 1) }), ("좁게", { set(max(2, now / 1.3 - 1)) })])
    }
    /// 위(없으면 왼쪽)로 이어진 숫자를 찾아 =SUM() 을 넣는다. 여러 칸을 골랐으면 그 아래에.
    func autoSum() {
        commitEditing()
        let s = grid.selection
        func num(_ r: Int, _ c: Int) -> Bool { r >= 1 && c >= 1 && grid.book.cellInfo(sheet: grid.sheet, row: r, col: c)?.kind == 1 }
        if s.rows.count > 1, grid.cursor != grid.anchor {
            let r = s.rows.upperBound + 1
            put(s.cols.map { c in .init(row: r, col: c, text: "=SUM(\(CellRef.name(s.rows.lowerBound, c)):\(CellRef.name(s.rows.upperBound, c)))", style: nil) }); return
        }
        let c = grid.cursor
        var r0 = c.row - 1
        while num(r0, c.col) { r0 -= 1 }
        if r0 < c.row - 1 { put([.init(row: c.row, col: c.col, text: "=SUM(\(CellRef.name(r0 + 1, c.col)):\(CellRef.name(c.row - 1, c.col)))", style: nil)]); return }
        var c0 = c.col - 1
        while num(c.row, c0) { c0 -= 1 }
        if c0 < c.col - 1 { put([.init(row: c.row, col: c.col, text: "=SUM(\(CellRef.name(c.row, c0 + 1)):\(CellRef.name(c.row, c.col - 1)))", style: nil)]); return }
        beginEditing("=SUM()"); editor?.model.moveHorizontal(forward: false, extend: false)
    }
    func askGoto() {
        ask("주소로 가기", "예: B12", fields: [("셀 주소", "", false)]) { v in
            guard let p = CellRef.parse(v[0].trimmingCharacters(in: .whitespaces)) else { return self.toast("주소가 아닙니다") }
            self.commitEditing(); self.grid.select(.init(row: p.row, col: p.col))
        }
    }
    func askFind() {
        ask("찾기·바꾸기", "바꿀 글을 비워 두면 찾기만 합니다. 여러 칸을 골랐으면 그 안에서만 바꿉니다.", fields: [("찾을 글", lastFind, false), ("바꿀 글", "", false)]) { v in
            self.lastFind = v[0]
            guard !v[0].isEmpty else { return }
            v[1].isEmpty ? self.findNext(true) : self.choose("‘\(v[0])’ → ‘\(v[1])’", nil, [("이 시트에서 모두 바꾸기", { self.replace(v[0], v[1], all: false) }), ("모든 시트에서 바꾸기", { self.replace(v[0], v[1], all: true) }), ("찾기만", { self.findNext(true) })])
        }
    }
    func findNext(_ forward: Bool) {
        guard !lastFind.isEmpty else { return askFind() }
        commitEditing()
        var hits = [ASHit](repeating: ASHit(), count: 2000)
        let n = Int(lastFind.withCString { as_find(grid.book.ptr, $0, &hits, UInt32(hits.count)) })
        let l = hits.prefix(min(n, hits.count)).filter { h in tabs.tabs.contains { $0.index == Int(h.sheet) } }
        guard !l.isEmpty else { return toast("‘\(lastFind)’ 없음") }
        func key(_ s: Int, _ r: Int, _ c: Int) -> Int { (s << 40) | (r << 16) | c }
        let me = key(grid.sheet, grid.cursor.row, grid.cursor.col)
        let h = forward ? l.first { key(Int($0.sheet), Int($0.row), Int($0.col)) > me } ?? l[0] : l.last { key(Int($0.sheet), Int($0.row), Int($0.col)) < me } ?? l[l.count - 1]
        if Int(h.sheet) != grid.sheet { go(Int(h.sheet)) }
        grid.select(.init(row: Int(h.row), col: Int(h.col))); toast("\(n)곳")
    }
    override func zoom(_ d: Int) {
        zoomStep = d == 0 ? 5 : min(Self.steps.count - 1, max(0, zoomStep + d))
        commitEditing(); grid.zoom = Self.steps[zoomStep]; grid.reveal(); grid.setNeedsDisplay(); refresh()
    }

    // MARK: 복사·붙이기

    func copyCells(cut: Bool) {
        let s = grid.selection
        guard s.rows.count * s.cols.count <= 50_000 else { return toast("5만 칸까지만 복사할 수 있습니다") }
        let cells = s.rows.map { r in s.cols.map { c in Workbook.Clip(row: r, col: c, text: (try? wb.editText(grid.sheet, r, c)) ?? "", style: wb.style(grid.sheet, r, c)) } }
        clip = (cells, cut, grid.sheet)
        AppClipboard.set(text: s.rows.map { r in s.cols.map { c in grid.book.cellInfo(sheet: grid.sheet, row: r, col: c).map { sheetString($0.display_text) } ?? "" }.joined(separator: "\t") }.joined(separator: "\n"), owner: self)
        clipText = AppClipboard.text
        toast(cut ? "오려 두었습니다" : "복사했습니다")
    }
    func pasteCells() {
        // 칸을 복사한 뒤에 글을 따로 복사했으면 그 글을 붙인다.
        if clip != nil, AppClipboard.text != clipText { clip = nil }
        guard let k = clip, let f = k.cells.first?.first else {
            guard let t = AppClipboard.text else { return }
            let s = grid.selection
            return put(t.components(separatedBy: "\n").enumerated().flatMap { r, l in l.components(separatedBy: "\t").enumerated().map { c, v in .init(row: s.rows.lowerBound + r, col: s.cols.lowerBound + c, text: v, style: nil) } })
        }
        let s = grid.selection, h = k.cells.count, w = k.cells[0].count
        // 고른 자리가 복사한 것의 배수면 되풀이해 채운다.
        let nr = !k.cut && s.rows.count % h == 0 ? s.rows.count / h : 1, nc = !k.cut && s.cols.count % w == 0 ? s.cols.count / w : 1
        guard h * nr * w * nc <= 50_000 else { return toast("너무 넓습니다") }
        var out: [Workbook.Clip] = []
        if k.cut, k.sheet == grid.sheet { out += k.cells.joined().map { .init(row: $0.row, col: $0.col, text: "", style: "0") } }
        for a in 0..<nr { for b in 0..<nc { for row in k.cells { for c in row {
            let r = s.rows.lowerBound + a * h + c.row - f.row, q = s.cols.lowerBound + b * w + c.col - f.col
            // 오려 붙이면 수식의 참조가 그대로고, 복사해 붙이면 옮겨 간 만큼 바뀐다.
            let t = c.text.hasPrefix("=") && !k.cut ? "=" + CellRef.shift(String(c.text.dropFirst()), dr: r - c.row, dc: q - c.col) : c.text
            out.append(.init(row: r, col: q, text: t, style: k.sheet == grid.sheet || true ? c.style : nil))
        } } } }
        put(out)
        if k.cut { clip = nil }
        grid.select(rows: s.rows.lowerBound...(s.rows.lowerBound + h * nr - 1), cols: s.cols.lowerBound...(s.cols.lowerBound + w * nc - 1))
    }
    func fill(down: Bool) {
        let s = grid.selection
        guard down ? s.rows.count > 1 : s.cols.count > 1 else { return }
        var out: [Workbook.Clip] = []
        for r in s.rows { for c in s.cols {
            let r0 = down ? s.rows.lowerBound : r, c0 = down ? c : s.cols.lowerBound
            if r == r0 && c == c0 { continue }
            let t = (try? wb.editText(grid.sheet, r0, c0)) ?? ""
            out.append(.init(row: r, col: c, text: t.hasPrefix("=") ? "=" + CellRef.shift(String(t.dropFirst()), dr: r - r0, dc: c - c0) : t, style: wb.style(grid.sheet, r0, c0)))
        } }
        put(out)
    }
    func clearCells() {
        let s = grid.selection
        guard s.rows.count * s.cols.count <= 50_000 else { return toast("너무 넓습니다") }
        put(s.rows.flatMap { r in s.cols.map { c in .init(row: r, col: c, text: "", style: nil) } })
    }

    // MARK: 키

    override func documentKey(_ code: Int, _ m: UIKeyModifierFlags) -> Bool {
        let sc = KeyboardProfileStore.shared.isShortcut(m), sh = m.contains(.shift), alt = m.contains(.alternate)
        let k = HIDKey.self
        if let e = editor {
            switch code {
            case k.f4: cycleAbsolute(); return true
            case k.returnKey, k.keypadEnter:
                if alt { e.model.newline(); placeEditor(); return true }
                commitEditing(); grid.move(sh ? -1 : 1, 0, extend: false); return true
            case k.tab: commitEditing(); grid.move(0, sh ? -1 : 1, extend: false); return true
            case k.up, k.down, k.left, k.right:
                let d = (code == k.up ? -1 : code == k.down ? 1 : 0, code == k.left ? -1 : code == k.right ? 1 : 0)
                if canPoint {       // 수식 짓는 중: 방향키로 칸을 가리킨다
                    let from = grid.pointing ?? (e.cell, e.cell)
                    let n = GridView.Cell(row: min(max(1, from.1.row + d.0), grid.rows), col: min(max(1, from.1.col + d.1), grid.cols))
                    point(sh ? from.0 : n, n); return true
                }
                // 새로 친 칸에서 방향키는 끝내고 옮기기, 고치는 중(F2)에는 글 안에서 옮기기.
                if e.fresh, !sh, !sc { commitEditing(); grid.move(d.0, d.1, extend: false); return true }
            default: break
            }
            grid.pointing = nil
            return e.view.handleKey(code, shift: sh, alt: alt, shortcut: sc)
        }
        if objectKey(code, m) { return true }
        if alt, code == k.down, pickFromList() { return true }
        switch code {
        case k.f9: recalc(); return true
        case k.up: sc ? grid.jump(-1, 0, extend: sh) : grid.move(-1, 0, extend: sh); return true
        case k.down: sc ? grid.jump(1, 0, extend: sh) : grid.move(1, 0, extend: sh); return true
        case k.left: sc ? grid.jump(0, -1, extend: sh) : grid.move(0, -1, extend: sh); return true
        case k.right: sc ? grid.jump(0, 1, extend: sh) : grid.move(0, 1, extend: sh); return true
        case k.tab: grid.move(0, sh ? -1 : 1, extend: false); return true
        case k.returnKey, k.keypadEnter: grid.move(sh ? -1 : 1, 0, extend: false); return true
        case k.pageUp, k.pageDown: sc ? nextSheet(code == k.pageDown ? 1 : -1) : grid.page(code == k.pageDown ? 1 : -1, extend: sh); return true
        case k.home: grid.select(.init(row: sc ? 1 : grid.cursor.row, col: 1), extend: sh); return true
        case k.end: grid.select(sc ? grid.lastUsed : .init(row: grid.cursor.row, col: grid.lastUsed.col), extend: sh); return true
        case k.f2: beginEditing(raw(grid.cursor)); editorIsFull(); return true
        case k.f3: findNext(!sh); return true
        case k.backspace, k.deleteForward: clearCells(); return true
        default: break
        }
        if sc {
            guard let l = LatinKeyMap.latin(code: code, shift: false) else { return false }
            switch l {
            case "c": copyCells(cut: false)
            case "x": copyCells(cut: true)
            case "v": pasteCells()
            case "z": history(!sh)
            case "y": history(false)
            case "a": grid.select(rows: 1...grid.lastUsed.row, cols: 1...grid.lastUsed.col)
            case "b": paint(CellPatch(bold: !look().bold))
            case "i": paint(CellPatch(italic: !look().italic))
            case "u": paint(CellPatch(underline: !look().underline))
            case "d": fill(down: true)
            case "r": fill(down: false)
            case "f": askFind()
            case "g": askGoto()
            case "5": paint(CellPatch(strike: !look().strike))
            case "1": showCommands()
            case "k": askLink()
            case "t": tableMenu()
            case "h": askFind()
            case ";": let d = Calendar.current.dateComponents([.year, .month, .day], from: Date()); beginEditing(String(format: "%04d-%02d-%02d", d.year ?? 0, d.month ?? 0, d.day ?? 0))
            default: return false
            }
            return true
        }
        if alt, LatinKeyMap.latin(code: code, shift: false) == "=" { autoSum(); return true }
        if KeyboardProfileStore.shared.isHangulToggle(code) { Self.hangul.toggle(); toast(Self.hangul ? "한글" : "영문"); return true }
        guard KeyInput.latin(code, shift: sh) != nil else { return false }
        beginEditing(nil)                       // 글자를 치면 새로 쓴다
        return editor?.view.handleKey(code, shift: sh, alt: false, shortcut: false) ?? false
    }
    func editorIsFull() { if var e = editor { e.fresh = false; editor = e } }
    override func documentEscape() -> Bool {
        if editor != nil { cancelEditing(); return true }
        if grid.cursor != grid.anchor { grid.select(grid.cursor); return true }
        return false
    }

    // MARK: 리모컨·마우스

    override func remote(_ t: UIPress.PressType) {
        switch t {
        case .upArrow: grid.move(-1, 0, extend: false)
        case .downArrow: grid.move(1, 0, extend: false)
        case .leftArrow: grid.move(0, -1, extend: false)
        case .rightArrow: grid.move(0, 1, extend: false)
        case .select:
            let c = master(grid.cursor)
            typeWithSystemKeyboard("\(CellRef.name(c.row, c.col)) 값", initial: raw(c)) { self.put([.init(row: c.row, col: c.col, text: $0, style: nil)]) }
        default: break
        }
    }
    var down: (cell: GridView.Cell, time: Double)?
    var pointingFrom: GridView.Cell?
    override func contentDown(_ p: CGPoint) {
        let t = stage.convert(p, to: tabs)
        if tabs.bounds.contains(t) { if let i = tabs.hit(t) { go(i) }; return }
        let g = stage.convert(p, to: grid)
        if let e = editor {
            if box.frame.contains(g) { e.view.pointerDown(grid.convert(g, to: e.view)); return }
            if canPoint, let c = grid.cell(at: g) { pointingFrom = c; point(c, c); return }
            commitEditing()
        }
        guard grid.bounds.contains(g) else { return }
        if let h = grid.header(at: g) {
            let rows: ClosedRange<Int> = h.row == nil ? 1...max(1, grid.lastUsed.row) : h.row!...h.row!
            let cols: ClosedRange<Int> = h.col == nil ? 1...max(1, grid.lastUsed.col) : h.col!...h.col!
            grid.select(rows: rows, cols: cols); return
        }
        if let i = object(at: grid.sheetPoint(g)) {
            dragging = (i, grid.sheetPoint(g)); if picked != i { selectObject(i) } else { let now = CACurrentMediaTime(); if now - lastObjectTap < 0.45 { dragging = nil; editObject(i) }; lastObjectTap = now }
            return
        }
        if picked != nil { picked = nil; grid.object = nil }
        guard let c = grid.cell(at: g) else { return }
        let now = CACurrentMediaTime()
        if let d = down, d.cell == c, now - d.time < 0.45 { down = nil; beginEditing(raw(c)); editorIsFull(); return }
        down = (c, now)
        grid.select(c, show: false)
    }
    override func contentDrag(_ p: CGPoint) {
        let g = stage.convert(p, to: grid)
        if let d = dragging, let i = picked, objects.indices.contains(i) {
            let q = grid.sheetPoint(g), o = objects[i]
            let dx: CGFloat = q.x - d.from.x, dy: CGFloat = q.y - d.from.y
            var f = CGRect(x: CGFloat(o.x), y: CGFloat(o.y), width: CGFloat(o.w), height: CGFloat(o.h))
            let corner: Bool = abs(d.from.x - f.maxX) < 10 && abs(d.from.y - f.maxY) < 10
            if corner { f.size.width = max(8, f.width + dx); f.size.height = max(8, f.height + dy) } else { f = f.offsetBy(dx: dx, dy: dy) }
            grid.object = f; return
        }
        guard let c = grid.cell(at: g) else { return }
        if let f = pointingFrom { point(f, c); return }
        if let e = editor { e.view.pointerDrag(grid.convert(g, to: e.view)); return }
        if down != nil, c != grid.cursor { grid.select(c, extend: true, show: false) }
    }
    override func contentUp(_ p: CGPoint) {
        pointingFrom = nil
        if dragging != nil, let i = picked, let b = grid.object, objects.indices.contains(i) {
            let o = objects[i]; dragging = nil
            let dx = Double(b.minX) - o.x, dy = Double(b.minY) - o.y, dw = Double(b.width) - o.w, dh = Double(b.height) - o.h
            if max(abs(dx), abs(dy)) > 1 || max(abs(dw), abs(dh)) > 1 { reshape(i, dx, dy, dw, dh) }
        }
        dragging = nil
    }
    var dragging: (index: Int, from: CGPoint)? { get { drag } set { drag = newValue } }
    override func contentWheel(_ n: Int, _ p: CGPoint) { grid.scroll(dx: 0, dy: CGFloat(-n) * 100) }
    override func contentPan(_ dx: CGFloat) { grid.scroll(dx: dx, dy: 0) }
    override func contentSecondary(_ p: CGPoint) {
        let t = stage.convert(p, to: tabs)
        if tabs.bounds.contains(t) { commitEditing(); if let i = tabs.hit(t) { go(i) }; return submenu("시트") }
        let g = stage.convert(p, to: grid)
        // 글을 고치는 칸 안이면 그 글의 메뉴.
        if let e = editor, e.view.bounds.contains(grid.convert(g, to: e.view)) { popMenu("", nil, e.view.editItems); return }
        commitEditing()
        if let h = grid.header(at: g) {
            let s = grid.selection
            if let r = h.row, !(s.rows.contains(r) && s.cols.count >= grid.lastUsed.col) { grid.select(rows: r...r, cols: 1...max(1, grid.lastUsed.col)) }
            if let c = h.col, !(s.cols.contains(c) && s.rows.count >= grid.lastUsed.row) { grid.select(rows: 1...max(1, grid.lastUsed.row), cols: c...c) }
            refresh(); return headerMenu(row: h.row != nil)
        }
        if let i = object(at: grid.sheetPoint(g)) { selectObject(i); editObject(i); return }
        if picked != nil { picked = nil; grid.object = nil }
        if let c = grid.cell(at: g) { let s = grid.selection; if !(s.rows.contains(c.row) && s.cols.contains(c.col)) { grid.select(c, show: false) } }
        cellMenu()
    }
    private var clipItems: [MenuItem] {
        let has = clip != nil || AppClipboard.text != nil
        return [MenuItem("오려 두기", icon: "ic.ed.cut", hint: "Ctrl+X") { self.copyCells(cut: true) }, MenuItem("복사", icon: "ic.ed.copy", hint: "Ctrl+C") { self.copyCells(cut: false) },
                MenuItem("붙이기", icon: "ic.ed.paste", hint: "Ctrl+V", enabled: has) { self.pasteCells() }, MenuItem("골라 붙이기", icon: "ic.ed.pastefmt", hint: "▸", enabled: clip != nil) { self.pasteSpecial() }, .line]
    }
    func cellMenu() {
        var l = clipItems
        l += [MenuItem("고치기", icon: "ic.st.edit", hint: "F2") { self.beginEditing(self.raw(self.grid.cursor)); self.editorIsFull() }, MenuItem("내용 지우기", icon: "ic.ed.erase", hint: "Delete") { self.clearCells() },
              MenuItem("행·열 넣기와 지우기", icon: "ic.tb.rowadd", hint: "▸") { self.rowColMenu() }, MenuItem("정렬·필터", icon: "ic.tb.sort", hint: "▸") { self.sortMenu() }, .line]
        l += [MenuItem("숫자 모양", icon: "ic.tb.formula", hint: "▸") { self.pickFormat() }, MenuItem("칸 색", icon: "ic.tb.fill") { self.pickColor(fill: true) }, MenuItem("글자 색", icon: "ic.ch.color") { self.pickColor(fill: false) },
              MenuItem("칸 합치기·나누기", icon: "ic.tb.merge") { self.mergeCells() }, .line]
        l += memoRows + [MenuItem("모든 기능", icon: "ic.ap.menu", hint: "F8") { self.showCommands() }]
        popMenu(addr.text ?? "", nil, l)
    }
    /// 행·열 머리글 위.
    private func headerMenu(row: Bool) {
        let n = row ? "행" : "열"
        popMenu("", nil, clipItems + [
            MenuItem(row ? "위에 행 넣기" : "왼쪽에 열 넣기", icon: row ? "ic.tb.rowadd" : "ic.tb.coladd") { self.slide(row: row, insert: true) }, MenuItem("\(n) 지우기", icon: row ? "ic.tb.rowdel" : "ic.tb.coldel") { self.slide(row: row, insert: false) }, MenuItem("내용 지우기", icon: "ic.ed.erase", hint: "Delete") { self.clearCells() }, .line,
            MenuItem(row ? "행 높이" : "열 너비", icon: "ic.tb.cellsize") { self.runCommand(self.commandGroups.first { $0.items.contains { $0.title == (row ? "행 높이" : "열 너비") } }?.title ?? "", row ? "행 높이" : "열 너비") },
            MenuItem("\(n) 숨기기") { self.runCommand(self.commandGroups.first { $0.items.contains { $0.title == n + " 숨기기" } }?.title ?? "", n + " 숨기기") },
            MenuItem("숨긴 \(n) 보이기") { self.runCommand(self.commandGroups.first { $0.items.contains { $0.title == "숨긴 \(n) 보이기" } }?.title ?? "", "숨긴 \(n) 보이기") },
        ] + (row ? [] : [.line, MenuItem("정렬·필터", icon: "ic.tb.sort", hint: "▸") { self.sortMenu() }]))
    }
    override func testPoint(_ p: String) -> CGPoint? {
        let k = p.split(separator: ":").map(String.init), n = k.count > 1 ? Int(k[1]) ?? 1 : 1
        switch k.first {
        case "행": let r = grid.rect(.init(row: n, col: 1), .init(row: n, col: 1)); return grid.convert(CGPoint(x: 12, y: r.midY), to: nil)
        case "열": let r = grid.rect(.init(row: 1, col: n), .init(row: 1, col: n)); return grid.convert(CGPoint(x: r.midX, y: 10), to: nil)
        case "탭": return stride(from: CGFloat(4), to: tabs.bounds.width, by: 8).map { CGPoint(x: $0 + 8, y: 12) }.first { tabs.hit($0) == n - 1 }.map { tabs.convert($0, to: nil) }
        default: return nil
        }
    }
    override var popAnchor: CGRect? {
        if let i = picked, objects.indices.contains(i), let o = grid.object { return grid.convert(grid.viewRect(o), to: nil) }
        let c = grid.cursor, r = grid.rect(c, c); return grid.window == nil || !grid.bounds.intersects(r) ? nil : grid.convert(r, to: nil)
    }
}
extension GridView: AutopilotReadable {
    /// 시험 운전용: 쓰던 범위의 보이는 값.
    var autopilotText: String {
        (1...min(60, max(1, Int(info.row_count)))).map { r in (1...min(12, max(1, Int(info.col_count)))).map { c in book.cellInfo(sheet: sheet, row: r, col: c).map { sheetString($0.display_text) } ?? "" }.joined(separator: "|") }.joined(separator: "\n")
    }
}
