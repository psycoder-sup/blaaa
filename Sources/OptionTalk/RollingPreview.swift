import AppKit
import CoreText
import SwiftUI

struct RollingPreview {
    struct Row: Identifiable, Equatable {
        let id: Int
        let text: String
    }

    static let font = NSFont.systemFont(ofSize: 14, weight: .medium)
    private static let rollover = "… "
    private(set) var rows: [Row] = []
    private var window = ""
    private var earlier = ""
    private var rowBase = 0
    private var highWater = 0

    /// Returns true when a new line advances past the current partial.
    mutating func update(_ preview: String, width: CGFloat) -> Bool {
        let rolled = preview.hasPrefix(Self.rollover)
        let incoming = rolled ? String(preview.dropFirst(Self.rollover.count)) : preview
        let previous = earlier + window
        if rolled, !window.isEmpty, incoming != window,
           let overlap = Self.overlap(in: window, with: incoming) {
            earlier += window[..<overlap]
        } else if rolled, incoming != window {
            earlier = ""
            rowBase += highWater
            highWater = 0
        } else if !rolled {
            earlier = ""
        }
        window = incoming

        let transcript = earlier + window
        let stablePrefix = zip(previous, transcript).prefix { $0 == $1 }
        let stableEnd = stablePrefix.reduce(0) { $0 + String($1.0).utf16.count }
        let breaks = Self.sentenceBreaks(transcript, before: stableEnd)
        let attributed = NSAttributedString(string: transcript, attributes: [.font: Self.font])
        let typesetter = CTTypesetterCreateWithAttributedString(attributed)
        let text = transcript as NSString
        var offset = 0
        var count = 0
        var nextBreak = breaks.startIndex
        var visible: [Row] = []
        while offset < text.length {
            while nextBreak < breaks.endIndex, breaks[nextBreak] <= offset { nextBreak += 1 }
            let nextSentence = nextBreak < breaks.endIndex ? breaks[nextBreak] : text.length
            let suggested = CTTypesetterSuggestLineBreak(typesetter, offset, Double(max(14, width)))
            let length = min(max(text.rangeOfComposedCharacterSequence(at: offset).length, suggested), nextSentence - offset)
            let line = text.substring(with: NSRange(location: offset, length: length))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            offset += length
            if !line.isEmpty {
                visible.append(Row(id: rowBase + count, text: line))
                if visible.count > 3 { visible.removeFirst() }
                count += 1
            }
        }

        let advances = highWater > 0 && count > highWater
        rows = visible
        highWater = max(highWater, count)
        return advances
    }

    private static func sentenceBreaks(_ text: String, before stableEnd: Int) -> [Int] {
        var breaks: [Int] = []
        var count = 0
        for index in text.indices {
            let character = text[index]
            count += String(character).utf16.count
            guard count <= stableEnd else { break }
            let next = text.index(after: index)
            guard next < text.endIndex else { break }
            let sentenceEnd = "。！？".contains(character)
                || (".?!".contains(character) && text[next].isWhitespace)
            if sentenceEnd { breaks.append(count) }
        }
        return breaks
    }

    private static func overlap(in previous: String, with incoming: String) -> String.Index? {
        // Match only the previous decode window. Identical rows elsewhere in the transcript may be intentional repeats.
        var best: (index: String.Index, count: Int)?
        for index in previous.indices where previous[index] == incoming.first {
            let count = zip(previous[index...], incoming).prefix { $0 == $1 }.count
            guard count >= 6, count > (best?.count ?? 0) else { continue }
            best = (index, count)
        }
        return best?.index
    }
}

struct RollingPreviewLines: View {
    let text: String
    let width: CGFloat
    let reduceMotion: Bool
    @State private var preview = RollingPreview()
    private static let lineHeight: CGFloat = 18

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(preview.rows) { row in
                let current = row.id == preview.rows.last?.id
                PreviewLine(text: row.text, revealsChanges: current && !reduceMotion)
                    .anchorPreference(key: VoiceParticleAnchors.self, value: .bounds) { anchor in
                        VoiceParticleAnchors.Value(lines: reduceMotion ? [:] : [row.id: anchor])
                    }
                    .frame(height: Self.lineHeight)
                    .opacity(current ? 1 : row.id == preview.rows.first?.id && preview.rows.count == 3 ? 0.49 : 0.72)
                    .transition(.asymmetric(
                        insertion: .offset(y: Self.lineHeight).combined(with: .opacity),
                        removal: .offset(y: -Self.lineHeight).combined(with: .opacity)
                    ))
            }
        }
        .frame(width: width, height: 3 * Self.lineHeight, alignment: .bottomLeading)
        .clipped()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(preview.rows.map(\.text).joined(separator: " "))
        .accessibilityIdentifier("OptionTalkLivePreview")
        .onChange(of: width, initial: true) { _, _ in
            var resized = RollingPreview()
            _ = resized.update(text, width: width)
            preview = resized
        }
        .onChange(of: text) { _, current in
            var updated = preview
            let advances = updated.update(current, width: width)
            withAnimation(advances && !reduceMotion ? .easeOut(duration: 0.2) : nil) { preview = updated }
        }
    }
}

private struct PreviewLine: View {
    let text: String
    let revealsChanges: Bool
    @State private var stableWidth: CGFloat = 0

    var body: some View {
        let label = Text(text)
            .font(Font(RollingPreview.font))
            .lineLimit(1)
        if revealsChanges {
            let prefix = stableWidth
            label.keyframeAnimator(initialValue: 1.0, trigger: text) { content, opacity in
                content.mask(alignment: .leading) {
                    HStack(spacing: 0) {
                        Rectangle().frame(width: prefix)
                        Rectangle().opacity(opacity)
                    }
                }
            } keyframes: { _ in
                MoveKeyframe(0.74)
                CubicKeyframe(1.0, duration: 0.13)
            }
            .onChange(of: text) { previous, incoming in
                let prefixLength = zip(previous, incoming).prefix { $0 == $1 }.reduce(0) { $0 + String($1.0).utf16.count }
                let attributed = NSAttributedString(string: incoming, attributes: [.font: RollingPreview.font])
                stableWidth = CTLineGetOffsetForStringIndex(CTLineCreateWithAttributedString(attributed), prefixLength, nil)
            }
        } else {
            label
        }
    }
}
