#if SILOQUY_REDESIGN
import SwiftUI

struct EmberCaption: View {
    let words: String
    let centered: Bool

    /// Keep text layout bounded even when the stream sends the entire take.
    /// Keep a generous lead-in so wrapping settles before the visible lines.
    static func tail(_ words: String) -> String {
        words.suffix(200).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    // A streaming engine can revise any part of this text. The highlight
    // tracks the latest three words, not a claim about their accuracy.
    static func split(_ words: String) -> (earlier: String, latest: String) {
        var index = words.endIndex
        for _ in 0..<3 {
            while index > words.startIndex && words[words.index(before: index)].isWhitespace {
                words.formIndex(before: &index)
            }
            while index > words.startIndex && !words[words.index(before: index)].isWhitespace {
                words.formIndex(before: &index)
            }
        }
        return (String(words[..<index]), String(words[index...]))
    }

    private var caption: Text {
        let parts = Self.split(words)
        let earlier = Text(verbatim: parts.earlier).foregroundStyle(.white.opacity(0.76))
        let latest = Text(verbatim: parts.latest).fontWeight(.medium)
        let cursor = Text(verbatim: "\u{2009}\u{2060}▏").foregroundStyle(Color.ember)
        return Text("\(earlier)\(latest)\(cursor)")
    }

    var body: some View {
        caption
            .font(.system(size: 15))
            .multilineTextAlignment(centered ? .center : .leading)
            .lineSpacing(2)
            .frame(maxWidth: .infinity, alignment: centered ? .center : .leading)
            .fixedSize(horizontal: false, vertical: true)
            // SwiftUI's two-line head truncation keeps the *first* line
            // followed by the last. Anchor the entire block at the bottom.
            .frame(maxHeight: 40, alignment: .bottom)
            .fixedSize(horizontal: false, vertical: true)
            .clipped()
            .transaction { $0.disablesAnimations = true }
    }
}
#endif
