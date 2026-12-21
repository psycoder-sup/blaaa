import AppKit
import CoreText
import SwiftUI

struct RollingPreview {
    struct Row: Identifiable, Equatable {
        let id: Int
        let text: String
    }

    private struct SpokenCharacter {
        let index: String.Index
        let value: Character
        let endsWord: Bool
    }

    static let font = NSFont.systemFont(ofSize: 14, weight: .medium)
    private static let rollover = "… "
    private(set) var rows: [Row] = []
    private var window = ""
    private var earlier = ""
    private var rowBase = 0
    private var highWater = 0
    private var layoutWidth: CGFloat?

    /// Returns true when a new line advances past the current partial.
    mutating func update(_ preview: String, width: CGFloat) -> Bool {
        let rolled = preview.hasPrefix(Self.rollover)
        let incoming = rolled ? String(preview.dropFirst(Self.rollover.count)) : preview
        if layoutWidth == width, incoming == window, rolled || earlier.isEmpty { return false }
        layoutWidth = width
        let previous = earlier + window
        let overlap = rolled && incoming != window ? Self.overlap(in: window, with: incoming) : nil
        if let overlap {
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
        let stableEnd = zip(previous, transcript).prefix { $0 == $1 }.reduce(0) { $0 + String($1.0).utf16.count }
        var priorEnds: Set<Int> = []
        var stableSpeech = 0
        if overlap != nil {
            priorEnds = Set(Self.sentenceEnds(previous).map(\.spokenCount))
            stableSpeech = zip(previous.lazy.filter(Self.isSpoken), transcript.lazy.filter(Self.isSpoken))
                .prefix { $0 == $1 }.count
        }
        let breaks = Self.sentenceEnds(transcript).compactMap { offset, spokenCount in
            offset <= stableEnd || (spokenCount <= stableSpeech && priorEnds.contains(spokenCount)) ? offset : nil
        }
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

    private static func sentenceEnds(_ text: String) -> [(offset: Int, spokenCount: Int)] {
        var ends: [(Int, Int)] = []
        var offset = 0
        var spokenCount = 0
        for index in text.indices {
            let character = text[index]
            offset += String(character).utf16.count
            if isSpoken(character) { spokenCount += 1 }
            let next = text.index(after: index)
            let sentenceEnd = "。！？".contains(character)
                || (".?!".contains(character) && (next == text.endIndex || text[next].isWhitespace))
            if sentenceEnd { ends.append((offset, spokenCount)) }
        }
        return ends
    }

    private static func overlap(in previous: String, with incoming: String) -> String.Index? {
        let incomingSpeech = spokenCharacters(incoming)
        guard let first = incomingSpeech.first else { return nil }
        let leading = incoming[..<first.index]
        let previousSpeech = spokenCharacters(previous)
        let minimum = 6
        var best: (index: String.Index, rank: (context: Int, reachesTail: Int, exact: Int, spoken: Int))?
        var tied = false
        for start in previousSpeech.indices where previousSpeech[start].value == first.value {
            let matches = zip(previousSpeech[start...], incomingSpeech).prefix { $0.value == $1.value }.count
            guard matches >= minimum else { continue }
            let reachesTail = start + matches == previousSpeech.count
            var context = matches
            if !reachesTail, matches < incomingSpeech.count {
                // A shared fragment of the next word is weak evidence for an older repeat.
                let sharedBoundary = (minimum...matches).last {
                    previousSpeech[start + $0 - 1].endsWord && incomingSpeech[$0 - 1].endsWord
                }
                context = sharedBoundary ?? matches
            }
            var index = previousSpeech[start].index
            if !leading.isEmpty, previous[..<index].hasSuffix(leading) {
                index = previous.index(index, offsetBy: -leading.count)
            }
            let exact = zip(previous[index...], incoming).prefix { $0 == $1 }.count
            let rank = (context, reachesTail ? 1 : 0, exact, matches)
            if let best, rank <= best.rank {
                if rank == best.rank { tied = true }
                continue
            }
            best = (index, rank)
            tied = false
        }
        return tied ? nil : best?.index
    }

    private static func spokenCharacters(_ text: String) -> [SpokenCharacter] {
        text.indices.compactMap { index in
            let value = text[index]
            guard isSpoken(value) else { return nil }
            let next = text.index(after: index)
            return SpokenCharacter(index: index, value: value, endsWord: next == text.endIndex || !isSpoken(text[next]))
        }
    }

    private static func isSpoken(_ character: Character) -> Bool {
        !character.isWhitespace && !character.isPunctuation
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
