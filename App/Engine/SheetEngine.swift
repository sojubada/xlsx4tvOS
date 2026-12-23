import Foundation

/// argosheet 엔진 창구. 파일로만 열 수 있어 임시 파일을 거친다.
enum SheetEngine {
    static func open(_ data: Data) -> Result<SheetBook, Error> {
        let p = FileStore.temp("book.xlsx")
        defer { try? FileManager.default.removeItem(atPath: (p as NSString).deletingLastPathComponent) }
        do { try data.write(to: URL(fileURLWithPath: p)) } catch { return .failure(error) }
        let (b, note) = SheetBook.open(path: p)
        if let b, b.sheetCount > 0 { return .success(b) }
        return .failure(ZipError("엑셀 엔진이 열지 못했습니다" + (note.isEmpty ? "" : " — \(note)")))
    }
    /// 수식 칸의 계산값. 엔진이 모르는 함수(#NAME?)면 nil — 파일에 있던 값을 지우지 않는다.
    static func value(_ b: SheetBook, _ s: Int, _ r: Int, _ c: Int) -> CalcValue? {
        guard let i = b.cellInfo(sheet: s, row: r, col: c) else { return nil }
        let t = sheetString(i.display_text)
        switch i.kind {
        case 1: return i.num_value.isFinite ? .number(i.num_value) : nil
        case 2: return t.utf8.count >= 510 ? nil : .text(t)
        case 3: return .bool(t.uppercased() == "TRUE" || i.num_value != 0)
        case 4: return t == "#NAME?" ? nil : .error(t)
        default: return nil
        }
    }
}
