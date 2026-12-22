import AppKit
import CoreText
import SwiftUI

struct RollingPreview {
    struct Row: Identifiable, Equatable {
        let id: Int
        let text: String
    }

    struct Glyph: Equatable {
        let row: Int
        let character: Character
        let bounds: Range<CGFloat>
        var centerX: CGFloat { (bounds.lowerBound + bounds.upperBound) / 2 }
    }

    private struct SpokenCharacter {
        let index: String.Index
        let value: Character
        let endsWord: Bool
    }

    static let font = NSFont.systemFont(ofSize: 14, weight: .medium)
    private static let rollover = "… "
    private(set) var rows: [Row] = []
    private(set) var stableRows: Set<Int> = []
    private(set) var glyphs: [Glyph] = []
    private(set) var revision = 0
    private(set) var scrolls = false
    private var window = ""
    private var earlier = ""
    private var rowBase = 0
    private var highWater = 0
    private var layoutWidth: CGFloat?
    private var breaks: [Int] = []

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
        let stablePrefix = zip(previous, transcript).prefix { $0 == $1 }
        let oldPrefix = stablePrefix.reduce(0) { $0 + String($1.0).utf16.count }
        let stableEnd = stablePrefix.reduce(0) { $0 + String($1.1).utf16.count }
        if transcript != previous {
            var priorEnds: Set<Int> = []
            var stableSpeech = 0
            if overlap != nil {
                priorEnds = Set(Self.sentenceEnds(previous).map(\.spokenCount))
                stableSpeech = zip(previous.lazy.filter(Self.isSpoken), transcript.lazy.filter(Self.isSpoken))
                    .prefix { $0 == $1 }.count
            }
            breaks = Self.sentenceEnds(transcript).compactMap { offset, spokenCount in
                offset <= stableEnd || (spokenCount <= stableSpeech && priorEnds.contains(spokenCount)) ? offset : nil
            }
        }
        let attributed = NSAttributedString(string: transcript, attributes: [.font: Self.font])
        let typesetter = CTTypesetterCreateWithAttributedString(attributed)
        let text = transcript as NSString
        var offset = 0
        var count = 0
        var nextBreak = breaks.startIndex
        var visible: [(row: Row, start: Int, stable: Bool)] = []
        while offset < text.length {
            while nextBreak < breaks.endIndex, breaks[nextBreak] <= offset { nextBreak += 1 }
            let nextSentence = nextBreak < breaks.endIndex ? breaks[nextBreak] : text.length
            let suggested = CTTypesetterSuggestLineBreak(typesetter, offset, Double(max(14, width)))
            let length = min(max(text.rangeOfComposedCharacterSequence(at: offset).length, suggested), nextSentence - offset)
            let slice = text.substring(with: NSRange(location: offset, length: length))
            let line = slice.trimmingCharacters(in: .whitespacesAndNewlines)
            let start = offset + slice.prefix(while: \.isWhitespace).utf16.count
            offset += length
            if !line.isEmpty {
                let row = Row(id: rowBase + count, text: line)
                visible.append((row, start, offset <= (breaks.last ?? 0)))
                if visible.count > 3 { visible.removeFirst() }
                count += 1
            }
        }

        let advances = highWater > 0 && count > highWater
        scrolls = rows.count == 3 && visible.count == 3 && visible.first?.row.id == rows[1].id
        rows = visible.map(\.row)
        stableRows = Set(visible.filter(\.stable).map(\.row.id))
        if transcript != previous {
            revision += 1
            let changes = Self.changedOffsets(previous: previous.utf16.dropFirst(oldPrefix), current: transcript.utf16.dropFirst(stableEnd), start: stableEnd)
            let candidates = visible.flatMap { entry in
                var offset = 0
                let line = Self.line(entry.row.text)
                return entry.row.text.compactMap { character -> Glyph? in
                    let start = offset
                    offset += String(character).utf16.count
                    guard changes.contains(entry.start + start), !character.isWhitespace else { return nil }
                    let left = CTLineGetOffsetForStringIndex(line, start, nil)
                    let right = CTLineGetOffsetForStringIndex(line, offset, nil)
                    return Glyph(row: entry.row.id, character: character, bounds: min(left, right)..<max(left, right))
                }
            }
            glyphs = Array(candidates.suffix(VoiceParticleFlight.capacity))
        } else {
            glyphs = []
        }
        highWater = max(highWater, count)
        return advances
    }

    static func line(_ text: String) -> CTLine {
        CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
    }

    private static func changedOffsets(previous: String.UTF16View.SubSequence, current: String.UTF16View.SubSequence, start: Int) -> Set<Int> {
        let previousTail = String(decoding: previous, as: UTF16.self)
        let currentTail = String(decoding: current, as: UTF16.self)
        let suffix = zip(previousTail.reversed(), currentTail.reversed()).prefix { $0 == $1 }.count
        let oldMiddle = previousTail.dropLast(suffix)
        let newMiddle = currentTail.dropLast(suffix)
        let old = Array(oldMiddle.suffix(128))
        let new = Array(newMiddle.suffix(128))
        let inserted = Set(new.difference(from: old).insertions.compactMap { change in
            if case .insert(let offset, _, _) = change { return offset }
            return nil
        })
        var utf16Offset = start + newMiddle.utf16.count - new.reduce(0) { $0 + String($1).utf16.count }
        var changes: Set<Int> = []
        for (index, character) in new.enumerated() {
            if inserted.contains(index) { changes.insert(utf16Offset) }
            utf16Offset += String(character).utf16.count
        }
        return changes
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

struct OverlayPreview {
    static let lineHeight: CGFloat = 18
    static let horizontalPadding: CGFloat = 24
    static let verticalPadding: CGFloat = 14
    private static let minimumWidth: CGFloat = 96
    private static let widthStep: CGFloat = 12
    private(set) var transcript = RollingPreview()
    private(set) var formation: GlyphFormation?
    private(set) var width: CGFloat = 0
    private var preferredWidth = minimumWidth
    private var input = ""
    private var maximumWidth: CGFloat = 0

    var size: CGSize? {
        guard width > 0, !transcript.rows.isEmpty else { return nil }
        return CGSize(width: width, height: CGFloat(transcript.rows.count) * Self.lineHeight + Self.verticalPadding)
    }

    mutating func update(_ text: String, maximumWidth: CGFloat) -> Bool {
        guard text != input || maximumWidth != self.maximumWidth else { return false }
        input = text
        self.maximumWidth = maximumWidth
        if preferredWidth < maximumWidth {
            let sample = text.hasPrefix("… ") ? text.dropFirst(2) : text[...]
            let measured = sample.split(whereSeparator: \.isNewline).map {
                CGFloat(CTLineGetTypographicBounds(RollingPreview.line(String($0)), nil, nil, nil))
            }.max() ?? 0
            let padded = measured + Self.horizontalPadding + 2
            preferredWidth = max(preferredWidth, ceil(padded / Self.widthStep) * Self.widthStep)
        }
        width = min(preferredWidth, maximumWidth)
        let previousRevision = transcript.revision
        _ = transcript.update(text, width: max(1, width - Self.horizontalPadding))
        if transcript.glyphs.isEmpty {
            formation = nil
        } else if transcript.revision != previousRevision {
            formation = GlyphFormation(glyphs: transcript.glyphs)
        }
        return true
    }
}

struct RollingPreviewLines: View {
    let preview: OverlayPreview
    let reduceMotion: Bool
    let formation: GlyphFormation?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let rows = preview.transcript.rows
        let width = max(1, preview.width - OverlayPreview.horizontalPadding)
        let lineHeight = OverlayPreview.lineHeight
        ZStack(alignment: .topLeading) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                let stable = preview.transcript.stableRows.contains(row.id)
                let label = Text(row.text)
                    .font(Font(RollingPreview.font))
                    .lineLimit(1)
                    .foregroundStyle(tone(stable: stable))
                    .contentTransition(.identity)
                    .frame(width: width, height: lineHeight, alignment: .leading)
                formed(label, row: row.id)
                    .anchorPreference(key: VoiceParticleAnchors.self, value: .bounds) { anchor in
                        VoiceParticleAnchors.Value(lines: reduceMotion ? [:] : [row.id: anchor])
                    }
                    .offset(y: CGFloat(index) * lineHeight)
                    .transition(.asymmetric(
                        insertion: .offset(y: lineHeight),
                        removal: .offset(y: -lineHeight)
                    ))
            }
        }
        .animation(reduceMotion || !preview.transcript.scrolls ? nil : .easeOut(duration: 0.18), value: rows.map(\.id))
        .frame(width: width, height: CGFloat(rows.count) * lineHeight, alignment: .topLeading)
        .clipped()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(rows.map(\.text).joined(separator: " "))
        .accessibilityIdentifier("OptionTalkLivePreview")
    }

    @ViewBuilder
    private func formed(_ label: some View, row: Int) -> some View {
        if let formation,
           formation.glyphs.contains(where: { $0.row == row }) {
            let glyphs = formation.glyphs.enumerated().filter { $0.element.row == row }
                .sorted { $0.element.bounds.lowerBound < $1.element.bounds.lowerBound }
            TimelineView(.animation(minimumInterval: 1.0 / 60)) { tick in
                let elapsed = formation.elapsed(at: tick.date)
                label.mask {
                    Canvas { context, size in
                        var edge: CGFloat = 0
                        for (index, glyph) in glyphs {
                            let left = max(edge, min(size.width, glyph.bounds.lowerBound))
                            let right = max(left, min(size.width, glyph.bounds.upperBound))
                            let solid = CGRect(x: edge, y: 0, width: left - edge, height: size.height)
                            let forming = CGRect(x: left, y: 0, width: right - left, height: size.height)
                            context.fill(Path(solid), with: .color(.white))
                            context.fill(Path(forming), with: .color(.white.opacity(GlyphFormation.ink(elapsed: elapsed, index: index))))
                            edge = right
                        }
                        let tail = CGRect(x: edge, y: 0, width: size.width - edge, height: size.height)
                        context.fill(Path(tail), with: .color(.white))
                    }
                }
            }
        } else {
            label
        }
    }

    private func tone(stable: Bool) -> Color {
        let increased = contrast == .increased
        if colorScheme == .dark {
            return Color(white: stable ? 1 : increased ? 0.91 : 0.81)
        }
        return Color(white: stable ? 0.06 : increased ? 0.16 : 0.27)
    }
}
