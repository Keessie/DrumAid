import SwiftUI
import CoreText

/// SMuFL code points of the Bravura music font that the drum notation uses.
enum SMuFL {
    static let noteheadBlack: UInt16 = 0xE0A4
    static let noteheadX: UInt16 = 0xE0A9
    static let percussionClef: UInt16 = 0xE069
    static let restQuarter: UInt16 = 0xE4E5
    static let rest8th: UInt16 = 0xE4E6
    static let rest16th: UInt16 = 0xE4E7
    static let augmentationDot: UInt16 = 0xE1E7
    static let flag8thUp: UInt16 = 0xE240
    static let flag16thUp: UInt16 = 0xE242

    static func timeSigDigit(_ digit: Int) -> UInt16 { 0xE080 + UInt16(max(0, min(9, digit))) }
}

/// The Bravura font (SIL Open Font License, Resources/Bravura.otf) as glyph outlines. Glyphs are drawn as paths, so the
/// baseline and the origin are exact (a text view would add its own line box).
final class BravuraFont {
    static let shared = BravuraFont()

    private let cgFont: CGFont?
    private var cache: [String: Path] = [:]

    var isAvailable: Bool { cgFont != nil }

    private init() {
        if let url = Bundle.main.url(forResource: "Bravura", withExtension: "otf"),
           let provider = CGDataProvider(url: url as CFURL) {
            cgFont = CGFont(provider)
        } else {
            cgFont = nil
        }
    }

    /// Outline of a glyph for a staff space of `space` points (the font is 4 staff spaces per em).
    /// Coordinates are y-up with the origin at the glyph's baseline point; the painter flips them.
    func path(_ code: UInt16, space: CGFloat) -> Path? {
        guard let font = cgFont else { return nil }
        let key = "\(code)@\(Int((space * 10).rounded()))"
        if let cached = cache[key] { return cached }
        let ctFont = CTFontCreateWithGraphicsFont(font, space * 4, nil, nil)
        var character = code
        var glyph = CGGlyph()
        guard CTFontGetGlyphsForCharacters(ctFont, &character, &glyph, 1),
              let outline = CTFontCreatePathForGlyph(ctFont, glyph, nil) else { return nil }
        let path = Path(outline)
        cache[key] = path
        return path
    }
}
