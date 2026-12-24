// 셀 그리기 — sojubada/argo 의 ArgoSheetViewer.swift · ArgoSheetChrome.swift 에서 그리는 부분만 옮겼다.
// 고친 것: 타일 뷰에서 떼어 SheetPainter 로 묶고, 이름을 바꿨다.
import CoreText
import ImageIO
import UIKit

/// Rust 쪽 ASBook 을 붙드는 상자.
///
/// 타일은 백그라운드 큐에서 그려지므로, 뷰어를 닫는 순간에도 그리는 중일 수 있다.
/// 포인터를 뷰컨트롤러가 직접 닫으면 그리던 쪽이 풀린 메모리를 읽어 앱이 죽는다.
/// 타일 작업이 이 상자를 강하게 잡고 있으므로, 마지막 작업이 끝난 뒤에야 닫힌다.
final class SheetBook {
    let ptr: OpaquePointer

    private init(ptr: OpaquePointer) { self.ptr = ptr }

    /// 파일을 연다. 실패하면 (nil, 이유). 무거우니 메인 스레드에서 부르지 않는다.
    static func open(path: String) -> (SheetBook?, String) {
        as_set_timezone_offset(Int32(TimeZone.current.secondsFromGMT()))
        let p: OpaquePointer? = path.withCString { as_open($0) }
        guard let p = p else {
            // as_last_note 는 스레드마다 따로라서 연 스레드에서 바로 읽는다.
            let note = as_last_note().map { String(cString: $0) } ?? ""
            return (nil, note)
        }
        return (SheetBook(ptr: p), "")
    }

    deinit { as_close(ptr) }

    var sheetCount: Int { Int(as_sheet_count(ptr)) }

    func sheetInfo(_ index: Int) -> ASSheetInfo? {
        var info = ASSheetInfo()
        return as_sheet_info(ptr, UInt32(index), &info) ? info : nil
    }

    func cellInfo(sheet: Int, row: Int, col: Int) -> ASCellInfo? {
        var info = ASCellInfo()
        return as_cell_info(ptr, UInt32(sheet), UInt32(row), UInt32(col), &info) ? info : nil
    }

    /// P6: 시트 탭 색상이 지정되어 있으면 UIColor 로 돌려준다.
    func sheetTabColor(_ index: Int) -> UIColor? {
        var c = ASColor()
        guard as_sheet_tab_color(ptr, UInt32(index), &c) else { return nil }
        return UIColor(red: CGFloat(c.r) / 255.0,
                       green: CGFloat(c.g) / 255.0,
                       blue: CGFloat(c.b) / 255.0,
                       alpha: CGFloat(c.a) / 255.0)
    }
}

/// C 고정 길이 글자 배열(튜플)을 String 으로. 0 이 없으면 배열 끝까지.
func sheetString<T>(_ tuple: T) -> String {
    withUnsafeBytes(of: tuple) { raw -> String in
        let bytes = raw.bindMemory(to: UInt8.self)
        let n = bytes.firstIndex(of: 0) ?? bytes.count
        return String(decoding: bytes.prefix(n), as: UTF8.self)
    }
}


enum SheetPainter {
    static let overlayMaxPx: CGFloat = 2048

    /// 백그라운드. 차트·도형은 그리기 목록(틀 기준 0..w, 0..h pt), 그림은 원본 바이트, EMF 는 RGBA.
    static func drawOverlay(book: SheetBook, sheet: UInt32, index: UInt32, info: ASOverlayInfo,
                                    screenSize: CGSize, screenScale: CGFloat, palette: SheetPalette) -> CGImage? {
        switch info.kind {
        case 0, 3:
            guard let dl = as_sheet_overlay_drawlist(book.ptr, sheet, index) else { return nil }
            defer { as_drawlist_free(dl) }
            let fw = CGFloat(info.frame_pt.w), fh = CGFloat(info.frame_pt.h)
            let w0 = screenSize.width * screenScale, h0 = screenSize.height * screenScale
            guard fw > 0, fh > 0, w0 > 0, h0 > 0 else { return nil }
            let k = min(1, overlayMaxPx / max(w0, h0))
            let pw = max(1, Int(ceil(w0 * k))), ph = max(1, Int(ceil(h0 * k)))
            guard let ctx = CGContext(data: nil, width: pw, height: ph, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            ctx.clear(CGRect(x: 0, y: 0, width: pw, height: ph))
            ctx.translateBy(x: 0, y: CGFloat(ph))
            ctx.scaleBy(x: CGFloat(pw) / fw, y: -CGFloat(ph) / fh)
            drawCommands(ctx, dl, palette)
            return ctx.makeImage()
        case 1:
            // 그림(PNG·JPEG)은 다크모드에서도 원본 색 그대로 둔다.
            var len: UInt32 = 0
            guard let p = as_sheet_overlay_bytes(book.ptr, sheet, index, &len), len > 0 else { return nil }
            let data = Data(bytes: p, count: Int(len))  // 복사해 둔다
            guard let src = CGImageSourceCreateWithData(data as CFData, nil),
                  CGImageSourceGetCount(src) > 0 else { return nil }
            // 압축 폭탄 방지: 원본 픽셀 수가 지나치면 열지 않는다.
            if let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
                let w = (props[kCGImagePropertyPixelWidth] as? Int) ?? 0
                let h = (props[kCGImagePropertyPixelHeight] as? Int) ?? 0
                if w <= 0 || h <= 0 || w > 30_000 || h > 30_000 || w * h > 100_000_000 { return nil }
            }
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: Int(overlayMaxPx),
            ]
            return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
        case 2:
            // EMF 래스터 그림도 다크모드에서 원본 색 그대로 둔다.
            let w = Int(info.pixel_width), h = Int(info.pixel_height)
            guard w > 0, h > 0, w <= 4096, h <= 4096 else { return nil }
            var len: UInt32 = 0
            guard let p = as_sheet_overlay_bytes(book.ptr, sheet, index, &len),
                  Int(len) == w * h * 4 else { return nil }
            let data = Data(bytes: p, count: Int(len))
            guard let provider = CGDataProvider(data: data as CFData) else { return nil }
            return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                           space: CGColorSpaceCreateDeviceRGB(),
                           bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                           provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        default:
            return nil
        }
    }

    /// 그리기 목록 하나를 그린다(타일·차트·도형 공용). ctx 는 이미 시트 pt 좌표로 맞춰져 있어야 한다.
    /// P6: 다크모드 색상 변환과 글자 굵기·최소 크기는 모두 이 경로의 `palette` 인자 하나로 통일한다.
    /// 인쇄할 때는 화면용 표시(메모 세모·필터 단추)와, 고르지 않았으면 눈금선을 뺀다.
    static func drawCommands(_ ctx: CGContext, _ dl: OpaquePointer, _ palette: SheetPalette = .lightDefault, grid: Bool = true, marks: Bool = true) {
        let count = Int(as_drawlist_count(dl))
        guard count > 0, let cmdPtr = as_drawlist_commands(dl) else { return }
        var strLen: UInt32 = 0
        let strPtr = as_drawlist_strings(dl, &strLen)

        for cmd in UnsafeBufferPointer(start: cmdPtr, count: count) {
            switch cmd.cmd_type {
            case 0: // Fill
                ctx.setFillColor(palette.fillColor(cmd.color1))
                ctx.fill(cgRect(cmd.rect))
            case 1: // Gradient (color1 → color2, 위→아래)
                drawGradient(ctx, cgRect(cmd.rect), palette.fillColor(cmd.color1), palette.fillColor(cmd.color2))
            case 2: // Pattern: 바탕(color2) 위에 무늬 색(color1)을 무늬 밀도만큼 섞어 칠한다.
                ctx.setFillColor(palette.fillColor(cmd.color2))
                ctx.fill(cgRect(cmd.rect))
                ctx.setFillColor(palette.fillColor(cmd.color1, alphaOverride: patternDensity(cmd.sub_type)))
                ctx.fill(cgRect(cmd.rect))
            case 3: // Line (rect = x1,y1,x2,y2)
                if !grid, cmd.sub_type == 0 { continue }
                drawLine(ctx, cmd, palette)
            case 4: // Text
                // 오프셋+길이를 Int 로 더한다(UInt32 끼리 더하면 넘칠 때 앱이 죽는다).
                let off = Int(cmd.text_offset), len = Int(cmd.text_len)
                guard let base = strPtr, len > 0, off >= 0, off + len <= Int(strLen) else { continue }
                let raw = UnsafeRawPointer(base).advanced(by: off)
                let text = String(decoding: UnsafeRawBufferPointer(start: raw, count: len), as: UTF8.self)
                drawText(ctx, text, cmd, palette)
            case 5: // Marker: 0 = 메모(오른쪽 위 빨간 삼각형), 1 = 자동 필터 단추
                if !marks { continue }
                let r = cgRect(cmd.rect)
                // 메모 표시(Marker)는 다크모드에서도 원본 색 그대로 유지
                ctx.setFillColor(cgColor(cmd.color1))
                if cmd.sub_type == 1 {
                    // 표·자동 필터 머리글 단추(보기 전용): 옅은 상자 + 아래 화살촉
                    if palette.isDark {
                        ctx.setFillColor(CGColor(srgbRed: 0.22, green: 0.25, blue: 0.30, alpha: 0.95))
                        ctx.fill(r)
                        ctx.setStrokeColor(CGColor(srgbRed: 0.45, green: 0.49, blue: 0.56, alpha: 1))
                        ctx.setLineWidth(0.5)
                        ctx.stroke(r)
                        ctx.setFillColor(CGColor(srgbRed: 0.82, green: 0.85, blue: 0.90, alpha: 1))
                    } else {
                        ctx.setFillColor(CGColor(srgbRed: 0.94, green: 0.95, blue: 0.97, alpha: 0.95))
                        ctx.fill(r)
                        ctx.setStrokeColor(CGColor(srgbRed: 0.65, green: 0.68, blue: 0.73, alpha: 1))
                        ctx.setLineWidth(0.5)
                        ctx.stroke(r)
                        ctx.setFillColor(CGColor(srgbRed: 0.25, green: 0.28, blue: 0.32, alpha: 1))
                    }
                    ctx.move(to: CGPoint(x: r.minX + r.width * 0.25, y: r.minY + r.height * 0.4))
                    ctx.addLine(to: CGPoint(x: r.maxX - r.width * 0.25, y: r.minY + r.height * 0.4))
                    ctx.addLine(to: CGPoint(x: r.midX, y: r.maxY - r.height * 0.3))
                } else {
                    ctx.move(to: CGPoint(x: r.minX, y: r.minY))
                    ctx.addLine(to: CGPoint(x: r.maxX, y: r.minY))
                    ctx.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
                }
                ctx.closePath()
                ctx.fillPath()
            case 6: // 조건부 서식 데이터 막대 (다크모드에서도 막대 색 그대로 유지)
                let clip = cgRect(cmd.clip_rect), bar = cgRect(cmd.rect)
                ctx.saveGState()
                ctx.clip(to: clip)
                if bar.width > 0.2, bar.height > 0.2 {
                    ctx.setFillColor(cgColor(cmd.color1, alpha: 0.85))
                    ctx.fill(bar)
                }
                if cmd.align_vert == 1 {
                    let ax = CGFloat(cmd.stroke_width)
                    ctx.setStrokeColor(palette.lineColor(cmd.color2, isGrid: false))
                    ctx.setLineWidth(0.75)
                    ctx.setLineDash(phase: 0, lengths: [1.5, 1.5])
                    ctx.move(to: CGPoint(x: ax, y: clip.minY + 1))
                    ctx.addLine(to: CGPoint(x: ax, y: clip.maxY - 1))
                    ctx.strokePath()
                }
                ctx.restoreGState()
            case 7: // 조건부 서식 아이콘 (다크모드에서도 아이콘 색 그대로 유지)
                drawIcon(ctx, cmd)
            default:
                break
            }
        }
    }

    /// 아이콘 집합을 도형으로 그린다(그림 파일 없음). 화살표 계열은 단계에 따라 돌린다.
    static func drawIcon(_ ctx: CGContext, _ cmd: ASDrawCmd) {
        let box = cgRect(cmd.rect)
        guard box.width > 2, box.height > 2 else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.clip(to: cgRect(cmd.clip_rect))
        ctx.setFillColor(cgColor(cmd.color1))
        let step = Int(cmd.align_horiz)

        switch cmd.sub_type {
        case 2:
            ctx.fillEllipse(in: box.insetBy(dx: 0.8, dy: 0.8))
            return
        case 3:
            if step == 0 {          // 마름모
                ctx.move(to: CGPoint(x: box.midX, y: box.minY))
                ctx.addLine(to: CGPoint(x: box.maxX, y: box.midY))
                ctx.addLine(to: CGPoint(x: box.midX, y: box.maxY))
                ctx.addLine(to: CGPoint(x: box.minX, y: box.midY))
            } else if step == 1 {   // 세모
                ctx.move(to: CGPoint(x: box.midX, y: box.minY + 0.5))
                ctx.addLine(to: CGPoint(x: box.maxX, y: box.maxY - 0.5))
                ctx.addLine(to: CGPoint(x: box.minX, y: box.maxY - 0.5))
            } else {
                ctx.fillEllipse(in: box.insetBy(dx: 0.8, dy: 0.8))
                return
            }
            ctx.closePath()
            ctx.fillPath()
            return
        default:
            break
        }

        let angles: [CGFloat]
        switch cmd.sub_type {
        case 7: angles = [180, 135, 45, 0]
        case 8: angles = [180, 135, 90, 45, 0]
        default: angles = [180, 90, 0]
        }
        let deg = angles[min(max(step, 0), angles.count - 1)]
        let r = min(box.width, box.height) * 0.46
        ctx.translateBy(x: box.midX, y: box.midY)
        ctx.rotate(by: deg * .pi / 180)
        let headW = r * 0.92, baseY = -r * 0.10, shaftW = r * 0.42
        ctx.move(to: CGPoint(x: 0, y: -r))
        ctx.addLine(to: CGPoint(x: headW, y: baseY))
        ctx.addLine(to: CGPoint(x: shaftW, y: baseY))
        ctx.addLine(to: CGPoint(x: shaftW, y: r))
        ctx.addLine(to: CGPoint(x: -shaftW, y: r))
        ctx.addLine(to: CGPoint(x: -shaftW, y: baseY))
        ctx.addLine(to: CGPoint(x: -headW, y: baseY))
        ctx.closePath()
        ctx.fillPath()
    }

    static func cgRect(_ r: ASRect) -> CGRect {
        CGRect(x: CGFloat(r.x), y: CGFloat(r.y), width: CGFloat(r.w), height: CGFloat(r.h))
    }

    static func cgColor(_ c: ASColor, alpha: CGFloat? = nil) -> CGColor {
        CGColor(srgbRed: CGFloat(c.r) / 255, green: CGFloat(c.g) / 255, blue: CGFloat(c.b) / 255,
                alpha: alpha ?? CGFloat(c.a) / 255)
    }

    /// 엑셀 무늬(patternType) 번호 → 앞색 비율.
    static func patternDensity(_ id: UInt8) -> CGFloat {
        switch id {
        case 2: return 0.50   // mediumGray
        case 3: return 0.75   // darkGray
        case 4: return 0.25   // lightGray
        case 17: return 0.125 // gray125
        case 18: return 0.0625 // gray0625
        default: return 0.40  // 줄무늬·격자무늬류
        }
    }

    static func drawGradient(_ ctx: CGContext, _ r: CGRect, _ a: CGColor, _ b: CGColor) {
        guard r.width > 0, r.height > 0,
              let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                 colors: [a, b] as CFArray, locations: [0, 1]) else { return }
        ctx.saveGState()
        ctx.clip(to: r)
        ctx.drawLinearGradient(g, start: CGPoint(x: r.minX, y: r.minY), end: CGPoint(x: r.minX, y: r.maxY), options: [])
        ctx.restoreGState()
    }

    /// 선 13종(+격자선 0). 두께는 Rust 가 stroke_width 로 준다.
    static func drawLine(_ ctx: CGContext, _ cmd: ASDrawCmd, _ palette: SheetPalette) {
        let p1 = CGPoint(x: CGFloat(cmd.rect.x), y: CGFloat(cmd.rect.y))
        let p2 = CGPoint(x: CGFloat(cmd.rect.w), y: CGFloat(cmd.rect.h))
        let w = CGFloat(max(cmd.stroke_width, 0.25))
        ctx.saveGState()
        ctx.setStrokeColor(palette.lineColor(cmd.color1, isGrid: cmd.sub_type == 0))
        ctx.setLineCap(.butt)
        if cmd.sub_type == 12 { // double: 가는 선 두 줄, 사이 1pt
            let dx = p2.x - p1.x, dy = p2.y - p1.y
            let len = max(hypot(dx, dy), 0.001)
            let nx = -dy / len, ny = dx / len
            ctx.setLineWidth(0.6)
            for s in [-1.0, 1.0] as [CGFloat] {
                ctx.move(to: CGPoint(x: p1.x + nx * s, y: p1.y + ny * s))
                ctx.addLine(to: CGPoint(x: p2.x + nx * s, y: p2.y + ny * s))
            }
            ctx.strokePath()
            ctx.restoreGState()
            return
        }
        ctx.setLineWidth(w)
        let dash: [CGFloat]
        switch cmd.sub_type {
        case 1: dash = [0.75, 0.75]                        // hair
        case 2: dash = [1, 1]                              // dotted
        case 3, 7: dash = [3, 1, 1, 1, 1, 1]               // dashDotDot / mediumDashDotDot
        case 4, 9: dash = [3, 1, 1, 1]                     // dashDot / mediumDashDot
        case 5: dash = [3, 1]                              // dashed
        case 8: dash = [4, 1, 2, 1]                        // slantDashDot
        case 10: dash = [4, 2]                             // mediumDashed
        default: dash = []                                 // grid, thin, medium, thick
        }
        if !dash.isEmpty { ctx.setLineDash(phase: 0, lengths: dash.map { $0 * max(1, w) }) }
        ctx.move(to: p1)
        ctx.addLine(to: p2)
        ctx.strokePath()
        ctx.restoreGState()
    }

    // 글자 속성 비트 (argosheet.h AS_TEXT_FLAG_*)
    static let flagBold: UInt8 = 1 << 0
    static let flagItalic: UInt8 = 1 << 1
    static let flagUnderline: UInt8 = 1 << 2
    static let flagStrike: UInt8 = 1 << 3
    static let flagWrap: UInt8 = 1 << 4
    static let flagShrink: UInt8 = 1 << 5

    /// P6 글자 굵기:
    /// - textWeight == 0(보통): 기존과 동일
    /// - textWeight == 1(굵게, 기본) 및 2(아주 굵게): 보통 글자는 .semibold, 원래 굵은 글자는 .heavy
    /// - 한글 대체 글꼴은 weight trait 가 무시될 수 있으므로 attributed() 에서 음수 kCTStrokeWidthAttributeName 을 함께 부여한다.
    static func makeFont(size: CGFloat, flags: UInt8, textWeight: Int) -> CTFont {
        let isBold = (flags & flagBold) != 0
        let isItalic = (flags & flagItalic) != 0

        if textWeight >= 1 {
            let uiWeight: UIFont.Weight = isBold ? .heavy : .semibold
            var uiFont = UIFont.systemFont(ofSize: size, weight: uiWeight)
            if isItalic, let desc = uiFont.fontDescriptor.withSymbolicTraits(.traitItalic) {
                uiFont = UIFont(descriptor: desc, size: size)
            }
            return uiFont as CTFont
        }

        var font = CTFontCreateUIFontForLanguage(.system, size, nil)
            ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
        var traits: CTFontSymbolicTraits = []
        if isBold { traits.insert(.traitBold) }
        if isItalic { traits.insert(.traitItalic) }
        if !traits.isEmpty, let f = CTFontCreateCopyWithSymbolicTraits(font, size, nil, traits, traits) {
            font = f
        }
        return font
    }

    /// P6: 글자 굵기 획(kCTStrokeWidthAttributeName) + 최소 14pt 보장(sheetMinFont) + 다크모드 4.5:1 대비 보정 포함.
    static func drawText(_ ctx: CGContext, _ rawText: String, _ cmd: ASDrawCmd, _ palette: SheetPalette) {
        var box = cgRect(cmd.rect)
        guard box.width > 0, box.height > 0, !rawText.isEmpty else { return }
        ctx.saveGState()
        ctx.clip(to: cgRect(cmd.clip_rect))
        defer { ctx.restoreGState() }

        let flags = cmd.text_flags
        let align = cmd.align_horiz
        let indent = CGFloat(cmd.indent) * 7
        if indent > 0 {
            if align == 2 { box.size.width -= indent } else if align == 0 || align == 3 {
                box.origin.x += indent; box.size.width -= indent
            }
            guard box.width > 0 else { return }
        }

        var size = palette.effectiveFontSize(max(CGFloat(cmd.font_size_pt), 6))
        let color = palette.textColor(cmd.color1)
        let rotation = Int(cmd.rotation)
        let isBold = (flags & flagBold) != 0
        let strokePercent = palette.strokeWidthPercent(isCellBold: isBold)

        func attributed(_ s: String, _ font: CTFont) -> NSAttributedString {
            var dict: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
            ]
            // 한글 대체 글꼴에서도 3m 거리 가독성과 엑셀 원본 굵게/보통 차이를 유지하기 위해 음수 획(채우기+외곽선)을 적용한다.
            if strokePercent != 0 {
                dict[NSAttributedString.Key(kCTStrokeWidthAttributeName as String)] = NSNumber(value: Double(strokePercent))
                dict[NSAttributedString.Key(kCTStrokeColorAttributeName as String)] = color
            }
            return NSAttributedString(string: s, attributes: dict)
        }
        func lineWidth(_ line: CTLine) -> CGFloat { CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) }

        var text = rawText
        var font = makeFont(size: size, flags: flags, textWeight: palette.textWeight)

        // 세로쓰기(255): 글자를 한 자씩 위에서 아래로.
        if rotation == 255 {
            text = text.map { String($0) }.joined(separator: "\n")
        }
        let wrap = flags & flagWrap != 0 || rotation == 255

        // 셀에 맞춤: 한 줄 폭이 넘치면 글자를 줄인다(최소 4pt).
        if flags & flagShrink != 0 && !wrap {
            let w = lineWidth(CTLineCreateWithAttributedString(attributed(text, font)))
            if w > box.width, w > 0 {
                size = max(4, size * box.width / w)
                font = makeFont(size: size, flags: flags, textWeight: palette.textWeight)
            }
        }
        // 채우기(fill): 셀 폭이 찰 때까지 글자를 되풀이.
        if align == 3, !wrap {
            let w = lineWidth(CTLineCreateWithAttributedString(attributed(text, font)))
            if w > 0 && w < box.width {
                text = String(repeating: text, count: min(500, Int(box.width / w)))
            }
        }

        let angle: CGFloat
        if rotation >= 1 && rotation <= 90 { angle = CGFloat(rotation) * .pi / 180 }
        else if rotation > 90 && rotation <= 180 { angle = -CGFloat(rotation - 90) * .pi / 180 }
        else { angle = 0 }
        let layoutWidth = angle == 0 ? box.width : (abs(angle) > .pi / 4 ? box.height : box.width)

        var lines: [CTLine] = []
        for para in text.components(separatedBy: "\n") {
            let attr = attributed(para, font)
            if !wrap || para.isEmpty {
                lines.append(CTLineCreateWithAttributedString(attr))
                continue
            }
            let typesetter = CTTypesetterCreateWithAttributedString(attr)
            var start = 0
            let total = (para as NSString).length
            var guardN = 0
            while start < total && guardN < 2000 {
                var n = CTTypesetterSuggestLineBreak(typesetter, start, Double(max(layoutWidth, 1)))
                if n <= 0 { n = 1 }
                lines.append(CTTypesetterCreateLine(typesetter, CFRange(location: start, length: n)))
                start += n
                guardN += 1
            }
        }
        guard !lines.isEmpty else { return }

        let ascent = CTFontGetAscent(font), descent = CTFontGetDescent(font)
        let lineH = ascent + descent + CTFontGetLeading(font) + size * 0.1
        let blockH = lineH * CGFloat(lines.count)
        let maxLineW = lines.map(lineWidth).max() ?? 0

        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)

        if angle != 0 {
            ctx.translateBy(x: box.midX, y: box.midY)
            ctx.rotate(by: -angle)
            var y = -blockH / 2 + ascent
            for line in lines {
                ctx.textPosition = CGPoint(x: -lineWidth(line) / 2, y: y)
                CTLineDraw(line, ctx)
                y += lineH
            }
            return
        }

        let topY: CGFloat
        switch cmd.align_vert {
        case 0: topY = box.minY
        case 2: topY = box.maxY - blockH
        default: topY = box.minY + (box.height - blockH) / 2
        }
        var y = topY + ascent
        for (i, line) in lines.enumerated() {
            let w = lineWidth(line)
            var x: CGFloat
            switch align {
            case 1, 6: x = box.minX + (box.width - w) / 2
            case 2: x = box.maxX - w
            default: x = box.minX
            }
            var drawLine = line
            if (align == 4 && i < lines.count - 1) || align == 5,
               w > box.width * 0.5,
               let j = CTLineCreateJustifiedLine(line, 1.0, Double(box.width)) {
                drawLine = j
                x = box.minX
            }
            ctx.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(drawLine, ctx)
            let dw = lineWidth(drawLine)
            if flags & flagUnderline != 0 {
                ctx.setStrokeColor(color)
                ctx.setLineWidth(max(0.5, size / 16))
                ctx.move(to: CGPoint(x: x, y: y + descent * 0.5))
                ctx.addLine(to: CGPoint(x: x + dw, y: y + descent * 0.5))
                ctx.strokePath()
            }
            if flags & flagStrike != 0 {
                ctx.setStrokeColor(color)
                ctx.setLineWidth(max(0.5, size / 16))
                ctx.move(to: CGPoint(x: x, y: y - ascent * 0.32))
                ctx.addLine(to: CGPoint(x: x + dw, y: y - ascent * 0.32))
                ctx.strokePath()
            }
            y += lineH
        }
        _ = maxLineW
    }
}

struct SheetPalette: Equatable {
    let isDark: Bool
    let isChartOverlay: Bool
    let textWeight: Int   // 0: 보통, 1: 굵게(기본), 2: 아주 굵게
    let minFont14: Bool   // 화면 글자 크기(font_size_pt * zoom)가 14pt 미만이면 14pt로 보정
    let zoom: CGFloat

    static let lightDefault = SheetPalette(
        isDark: false,
        isChartOverlay: false,
        textWeight: 1,
        minFont14: false,
        zoom: 1.75
    )

    func forChartOverlay() -> SheetPalette {
        SheetPalette(
            isDark: isDark,
            isChartOverlay: true,
            textWeight: textWeight,
            minFont14: minFont14,
            zoom: zoom
        )
    }

    // MARK: 크롬·바탕 색상

    /// 빈 칸 및 타일·그리드 기본 바탕색 (밝은: #FFFFFF, 다크: #1C1E22, 다크 차트: #23262B)
    var canvasBackground: UIColor {
        if !isDark { return .white }
        return isChartOverlay
            ? UIColor(red: 0x23 / 255.0, green: 0x26 / 255.0, blue: 0x2B / 255.0, alpha: 1)
            : UIColor(red: 0x1C / 255.0, green: 0x1E / 255.0, blue: 0x22 / 255.0, alpha: 1)
    }

    var barBackground: UIColor {
        isDark
            ? UIColor(red: 0x14 / 255.0, green: 0x16 / 255.0, blue: 0x19 / 255.0, alpha: 1)
            : UIColor(red: 0.15, green: 0.17, blue: 0.21, alpha: 1)
    }

    var addrBadgeBackground: UIColor {
        isDark
            ? UIColor(red: 0x05 / 255.0, green: 0x96 / 255.0, blue: 0x69 / 255.0, alpha: 1)
            : UIColor(red: 0.06, green: 0.49, blue: 0.25, alpha: 1)
    }

    var primaryText: UIColor {
        isDark
            ? UIColor(red: 0xE6 / 255.0, green: 0xE8 / 255.0, blue: 0xEB / 255.0, alpha: 1)
            : .white
    }

    var secondaryText: UIColor {
        isDark
            ? UIColor(red: 0x9C / 255.0, green: 0xA3 / 255.0, blue: 0xAF / 255.0, alpha: 1)
            : UIColor(white: 0.78, alpha: 1)
    }

    var dividerColor: UIColor {
        isDark
            ? UIColor(red: 0x4B / 255.0, green: 0x55 / 255.0, blue: 0x63 / 255.0, alpha: 1)
            : UIColor(white: 0.45, alpha: 1)
    }

    var cursorBorderColor: CGColor {
        isDark
            ? CGColor(srgbRed: 0x10 / 255.0, green: 0xB9 / 255.0, blue: 0x81 / 255.0, alpha: 1)
            : CGColor(srgbRed: 0.06, green: 0.62, blue: 0.30, alpha: 1)
    }

    /// 커서 중심 십자 강조 반투명 한 장 (밝은: 검정 0.08, 다크: 흰색 0.07)
    var crossHairColor: UIColor {
        isDark
            ? UIColor(white: 1.0, alpha: 0.07)
            : UIColor(white: 0.0, alpha: 0.08)
    }

    // 머리글 색표
    var headerBackground: UIColor {
        isDark
            ? UIColor(red: 0x2B / 255.0, green: 0x2F / 255.0, blue: 0x36 / 255.0, alpha: 1)
            : UIColor(red: 0xF3 / 255.0, green: 0xF4 / 255.0, blue: 0xF6 / 255.0, alpha: 1)
    }

    var headerText: UIColor {
        isDark
            ? UIColor(red: 0xC9 / 255.0, green: 0xCE / 255.0, blue: 0xD6 / 255.0, alpha: 1)
            : UIColor(red: 0x37 / 255.0, green: 0x41 / 255.0, blue: 0x51 / 255.0, alpha: 1)
    }

    var headerBorder: UIColor {
        isDark
            ? UIColor(red: 0x3A / 255.0, green: 0x3E / 255.0, blue: 0x45 / 255.0, alpha: 1)
            : UIColor(red: 0xD1 / 255.0, green: 0xD5 / 255.0, blue: 0xDB / 255.0, alpha: 1)
    }

    var headerActiveBackground: UIColor {
        isDark
            ? UIColor(red: 0x14 / 255.0, green: 0x53 / 255.0, blue: 0x2D / 255.0, alpha: 1)
            : UIColor(red: 0xD1 / 255.0, green: 0xFA / 255.0, blue: 0xE5 / 255.0, alpha: 1)
    }

    var headerActiveText: UIColor {
        isDark
            ? UIColor(red: 0xBB / 255.0, green: 0xF7 / 255.0, blue: 0xD0 / 255.0, alpha: 1)
            : UIColor(red: 0x06 / 255.0, green: 0x5F / 255.0, blue: 0x46 / 255.0, alpha: 1)
    }

    var headerActiveAccentBand: UIColor {
        UIColor(red: 0x10 / 255.0, green: 0xB9 / 255.0, blue: 0x81 / 255.0, alpha: 1)
    }

    // MARK: 글자 크기·굵기 보조

    func effectiveFontSize(_ rawPt: CGFloat) -> CGFloat {
        guard minFont14, zoom > 0 else { return rawPt }
        let minSheetPt = 14.0 / zoom
        return max(rawPt, minSheetPt)
    }

    /// 한글 시스템 대체 글꼴에서 굵기 지정이 무시되는 현상을 보완하기 위한 음수 획 두께(%).
    /// 엑셀 원본의 보통/굵게 차이가 그대로 남도록 원래 굵은 셀에는 획을 더 준다.
    func strokeWidthPercent(isCellBold: Bool) -> CGFloat {
        switch textWeight {
        case 0:
            return 0
        case 2:
            return isCellBold ? -4.2 : -3.0
        default: // 1 (기본)
            return isCellBold ? -2.5 : -1.5
        }
    }

    // MARK: drawCommands 전용 색 변환

    /// 채우기(Fill·Gradient·Pattern) 색 변환.
    /// - 다크모드 일반 셀: HSL 로 바꿔 색상은 두고 밝기 `L' = 0.10 + 0.30 * L`, 채도 `* 0.85`.
    ///   단, 타일 기본 흰색 배경 채우기(#FFFFFF)는 `#1C1E22`로 맞춘다.
    /// - 다크모드 차트 오버레이: 거의 흰색(`L > 0.92`)인 배경만 `#23262B`로 바꾸고 차트 계열 색은 그대로 둔다.
    func fillColor(_ c: ASColor, alphaOverride: CGFloat? = nil) -> CGColor {
        let a = alphaOverride ?? (CGFloat(c.a) / 255.0)
        let r = CGFloat(c.r) / 255.0
        let g = CGFloat(c.g) / 255.0
        let b = CGFloat(c.b) / 255.0
        guard isDark else {
            return CGColor(srgbRed: r, green: g, blue: b, alpha: a)
        }

        let (h, s, l) = Self.rgbToHsl(r, g, b)
        if isChartOverlay {
            if l > 0.92 {
                return CGColor(srgbRed: 0x23 / 255.0, green: 0x26 / 255.0, blue: 0x2B / 255.0, alpha: a)
            }
            return CGColor(srgbRed: r, green: g, blue: b, alpha: a)
        }

        // 순수 흰색 바탕 칠하기 명령은 #1C1E22 로 통일
        if c.r == 255 && c.g == 255 && c.b == 255 {
            return CGColor(srgbRed: 0x1C / 255.0, green: 0x1E / 255.0, blue: 0x22 / 255.0, alpha: a)
        }

        _ = (h, s)
        // 밝은 채우기는 어둡게 뒤집고(흰색에 가까울수록 바탕색에 가깝게), 이미 어두운 채우기(머리글 줄 등)는
        // 밝기를 그대로 둔다. 색 기운은 RGB 차이를 줄여서 남긴다.
        // HSL 채도를 쓰지 않는 까닭: 흰색에 가까운 연한 파랑(239,246,255)은 HSL 채도가 100% 로 나와
        // 진한 파랑이 되어 버렸다(기기에서 줄무늬 행이 형광 파랑으로 보인 원인).
        let newL: CGFloat = l >= 0.5 ? min(0.40, 0.115 + (1.0 - l) * 0.8) : max(l, 0.14)
        let (nr, ng, nb) = Self.shift(r, g, b, from: l, to: newL, keep: l >= 0.5 ? 0.55 : 0.8)
        return CGColor(srgbRed: nr, green: ng, blue: nb, alpha: a)
    }

    /// 밝기만 from → to 로 옮기고 색 차이(r-L, g-L, b-L)는 keep 배로 남긴다.
    static func shift(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat,
                      from l: CGFloat, to newL: CGFloat, keep: CGFloat) -> (CGFloat, CGFloat, CGFloat) {
        func f(_ c: CGFloat) -> CGFloat { (newL + (c - l) * keep).clamp(0.0, 1.0) }
        return (f(r), f(g), f(b))
    }

    /// 글자(Text) 색 변환.
    /// - 다크모드 차트: 거의 검정(`L < 0.25`)은 `#D0D4DA`, 나머지는 그대로.
    /// - 다크모드 일반 셀: 어두운 바탕(`#1C1E22`)과 WCAG 명도 대비 4.5:1 이상이 될 때까지 색상(H)은 유지한 채 밝기(L)만 올린다.
    ///   검정 글자는 `#E6E8EB` 부근이 된다.
    func textColor(_ c: ASColor) -> CGColor {
        let a = CGFloat(c.a) / 255.0
        let r = CGFloat(c.r) / 255.0
        let g = CGFloat(c.g) / 255.0
        let b = CGFloat(c.b) / 255.0
        guard isDark else {
            return CGColor(srgbRed: r, green: g, blue: b, alpha: a)
        }

        let (h, s, l) = Self.rgbToHsl(r, g, b)
        if isChartOverlay {
            if l < 0.25 {
                return CGColor(srgbRed: 0xD0 / 255.0, green: 0xD4 / 255.0, blue: 0xDA / 255.0, alpha: a)
            }
            return CGColor(srgbRed: r, green: g, blue: b, alpha: a)
        }

        _ = (h, s)
        // 채우기는 위에서 모두 어둡게(L ≤ 0.37) 바뀌므로 글자는 모두 밝게 둔다.
        // 어두운 글자(검정·짙은 색)는 밝게 뒤집고, 이미 밝은 글자(진한 머리글 위 흰 글자)는 그대로.
        // 예전에는 바탕(#1C1E22)만 보고 대비를 맞춰서, 색 칸 위 글자가 흐려졌다.
        if l >= 0.6 {
            return CGColor(srgbRed: r, green: g, blue: b, alpha: a)
        }
        let newL: CGFloat = 0.90 - l * 0.25
        let (nr, ng, nb) = Self.shift(r, g, b, from: l, to: newL, keep: 0.75)
        return CGColor(srgbRed: nr, green: ng, blue: nb, alpha: a)
    }

    /// 격자선 및 테두리(Line) 색 변환.
    /// - 다크모드 격자선: `#3A3E45`
    /// - 다크모드 테두리: `L' = 1.0 - 0.7 * L` (검정 테두리 -> 밝은 회색)
    /// - 다크모드 차트: 거의 검정(`L < 0.25`)인 축선은 `#D0D4DA`, 밝은 눈금선은 `#3A3E45`, 차트 계열 선은 그대로.
    func lineColor(_ c: ASColor, isGrid: Bool) -> CGColor {
        let a = CGFloat(c.a) / 255.0
        let r = CGFloat(c.r) / 255.0
        let g = CGFloat(c.g) / 255.0
        let b = CGFloat(c.b) / 255.0
        guard isDark else {
            return CGColor(srgbRed: r, green: g, blue: b, alpha: a)
        }

        if isGrid {
            return CGColor(srgbRed: 0x3A / 255.0, green: 0x3E / 255.0, blue: 0x45 / 255.0, alpha: a)
        }

        let (h, s, l) = Self.rgbToHsl(r, g, b)
        if isChartOverlay {
            if s < 0.12 {
                if l < 0.25 {
                    return CGColor(srgbRed: 0xD0 / 255.0, green: 0xD4 / 255.0, blue: 0xDA / 255.0, alpha: a)
                } else if l > 0.80 {
                    return CGColor(srgbRed: 0x3A / 255.0, green: 0x3E / 255.0, blue: 0x45 / 255.0, alpha: a)
                }
            }
            return CGColor(srgbRed: r, green: g, blue: b, alpha: a)
        }

        _ = (h, s)
        // 테두리: 검정 → 밝은 회색, 흰 테두리 → 어두운 회색(바탕과 구분만 되게).
        let newL = (0.80 - 0.55 * l).clamp(0.25, 0.85)
        let (nr, ng, nb) = Self.shift(r, g, b, from: l, to: newL, keep: 0.6)
        return CGColor(srgbRed: nr, green: ng, blue: nb, alpha: a)
    }

    // MARK: 색 공간 수학 헬퍼

    static func rgbToHsl(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> (CGFloat, CGFloat, CGFloat) {
        let maxV = max(r, max(g, b))
        let minV = min(r, min(g, b))
        let l = (maxV + minV) * 0.5
        if abs(maxV - minV) < 1e-6 {
            return (0, 0, l)
        }
        let d = maxV - minV
        let s = l > 0.5 ? d / (2.0 - maxV - minV) : d / (maxV + minV)
        var h: CGFloat
        if maxV == r {
            h = (g - b) / d + (g < b ? 6.0 : 0.0)
        } else if maxV == g {
            h = (b - r) / d + 2.0
        } else {
            h = (r - g) / d + 4.0
        }
        h /= 6.0
        return (h, s, l)
    }

    static func hslToRgb(_ h: CGFloat, _ s: CGFloat, _ l: CGFloat) -> (CGFloat, CGFloat, CGFloat) {
        if s < 1e-6 {
            return (l, l, l)
        }
        let q = l < 0.5 ? l * (1.0 + s) : l + s - l * s
        let p = 2.0 * l - q
        func hue2rgb(_ tIn: CGFloat) -> CGFloat {
            var t = tIn
            if t < 0 { t += 1 }
            if t > 1 { t -= 1 }
            if t < 1.0 / 6.0 { return p + (q - p) * 6.0 * t }
            if t < 0.5 { return q }
            if t < 2.0 / 3.0 { return p + (q - p) * (2.0 / 3.0 - t) * 6.0 }
            return p
        }
        return (hue2rgb(h + 1.0 / 3.0), hue2rgb(h), hue2rgb(h - 1.0 / 3.0))
    }

    static func relativeLuminance(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CGFloat {
        func lin(_ c: CGFloat) -> CGFloat {
            c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
    }

    static func contrastRatio(_ l1: CGFloat, _ l2: CGFloat) -> CGFloat {
        let hi = max(l1, l2)
        let lo = min(l1, l2)
        return (hi + 0.05) / (lo + 0.05)
    }
}

extension CGFloat {
    func clamp(_ lo: CGFloat, _ hi: CGFloat) -> CGFloat { Swift.min(Swift.max(self, lo), hi) }
}
