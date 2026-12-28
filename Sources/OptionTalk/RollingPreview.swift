import AppKit
import CoreText
import SwiftUI

struct RollingPreview {
    struct Row: Identifiable, Equatable {
        let id: Int
        let text: String
        let line: CTLine
        let baseline: CGFloat
        let trailingX: CGFloat

        init(id: Int, text: String) {
            self.id = id
            self.text = text
            let line = RollingPreview.line(text)
            self.line = line
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            CTLineGetTypographicBounds(line, &ascent, &descent, nil)
            baseline = (OverlayPreview.lineHeight + ascent - descent) / 2
            trailingX = CTLineGetOffsetForStringIndex(line, text.utf16.count, nil)
        }

        static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id && lhs.text == rhs.text }
    }

    struct Glyph: Equatable {
        let row: Int
        let character: Character
        let bounds: Range<CGFloat>
        let start: Date
    }

    struct Scroll {
        let outgoing: Row
        let stable: Bool
        let start: Date
        let travel: CGFloat
        var end: Date { start.addingTimeInterval(0.18) }

        func offset(at date: Date) -> CGFloat {
            let remaining = min(1, max(0, end.timeIntervalSince(date) / 0.18))
            return travel * remaining * remaining * remaining
        }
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
    private(set) var inkByRow: [Int: [Glyph]] = [:]
    private(set) var revision = 0
    private var fadeStarts: [Int: Date] = [:]
    private static let fadeDuration = 0.26

    private(set) var presentationEnd: Date?

    struct GlyphAppearance {
        let opacity: Double
        let blurRadius: CGFloat
    }

    static func appearance(at date: Date, since start: Date) -> GlyphAppearance {
        let progress = min(1, max(0, date.timeIntervalSince(start) / fadeDuration))
        let eased = progress * progress * (3 - 2 * progress)
        return GlyphAppearance(opacity: 0.40 + 0.60 * eased, blurRadius: 1.35 * (1 - eased))
    }

    private(set) var scroll: Scroll?
    private var window = ""
    private var earlier = ""
    private var rowBase = 0
    private var highWater = 0
    private var layoutWidth: CGFloat?
    private var breaks: [Int] = []

    /// Returns true when a new line advances past the current partial.
    mutating func update(_ preview: String, width: CGFloat, now: Date = Date()) -> Bool {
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
        var slices: [(id: Int, text: String, start: Int, stable: Bool)] = []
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
                slices.append((rowBase + count, line, start, offset <= (breaks.last ?? 0)))
                if slices.count > 3 { slices.removeFirst() }
                count += 1
            }
        }

        let advances = highWater > 0 && count > highWater
        let visible = slices.map { slice in
            let row = rows.first { $0.id == slice.id && $0.text == slice.text }
                ?? Row(id: slice.id, text: slice.text)
            return (row: row, start: slice.start, stable: slice.stable)
        }
        if rows.count == 3, visible.count == 3, visible.first?.row.id == rows[1].id {
            scroll = Scroll(outgoing: rows[0], stable: stableRows.contains(rows[0].id), start: now,
                            travel: OverlayPreview.lineHeight + (scroll?.offset(at: now) ?? 0))
        } else if let active = scroll, now >= active.end || rows.map(\.id) != visible.map(\.row.id) {
            scroll = nil
        }
        rows = visible.map(\.row)
        stableRows = Set(visible.filter(\.stable).map(\.row.id))
        if transcript != previous { revision += 1 }
        let changes = GraphemeChanges(previous: previous, current: transcript, prefix: stableEnd)
        let candidates = visible.flatMap { entry in
            var offset = 0
            let line = entry.row.line
            return entry.row.text.compactMap { character -> (Int, Int, Character, Range<CGFloat>, Date?)? in
                let start = offset
                offset += String(character).utf16.count
                guard !character.isWhitespace else { return nil }
                let position = entry.start + start
                var fade: Date?
                if let old = changes.previousOffset(for: position) {
                    guard let retained = fadeStarts[old], now.timeIntervalSince(retained) < Self.fadeDuration
                    else { return nil }
                    fade = retained
                }
                let left = CTLineGetOffsetForStringIndex(line, start, nil)
                let right = CTLineGetOffsetForStringIndex(line, offset, nil)
                return (position, entry.row.id, character, min(left, right)..<max(left, right), fade)
            }
        }
        fadeStarts.removeAll(keepingCapacity: true)
        let newCount = candidates.count { $0.4 == nil }
        let stagger = min(0.024, 0.16 / Double(max(1, newCount - 1)))
        var nextStart = now
        glyphs = candidates.map { position, row, character, bounds, retained in
            let start = retained ?? nextStart
            if retained == nil { nextStart = nextStart.addingTimeInterval(stagger) }
            fadeStarts[position] = start
            return Glyph(row: row, character: character, bounds: bounds, start: start)
        }
        inkByRow = Dictionary(grouping: glyphs, by: \.row).mapValues {
            $0.sorted { $0.bounds.lowerBound < $1.bounds.lowerBound }
        }
        presentationEnd = [glyphs.map(\.start).max()?.addingTimeInterval(Self.fadeDuration), scroll?.end]
            .compactMap { $0 }.max()
        highWater = max(highWater, count)
        return advances
    }

    static func line(_ text: String) -> CTLine {
        CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            .font: font, NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true
        ]))
    }

    private struct GraphemeChanges {
        let prefix: Int
        let suffixStart: Int
        let lengthDelta: Int
        let oldOffsets: [Int: Int]

        init(previous: String, current: String, prefix: Int) {
            self.prefix = prefix
            let oldTail = String(decoding: previous.utf16.dropFirst(prefix), as: UTF16.self)
            let newTail = String(decoding: current.utf16.dropFirst(prefix), as: UTF16.self)
            let suffix = zip(oldTail.reversed(), newTail.reversed()).prefix { $0 == $1 }
            let suffixWidth = suffix.reduce(0) { $0 + String($1.1).utf16.count }
            let oldMiddle = oldTail.dropLast(suffix.count)
            let newMiddle = newTail.dropLast(suffix.count)
            let old = Array(oldMiddle.suffix(128))
            let new = Array(newMiddle.suffix(128))
            lengthDelta = previous.utf16.count - current.utf16.count
            suffixStart = current.utf16.count - suffixWidth
            let difference = new.difference(from: old)
            let removed = Set(difference.removals.map {
                if case .remove(let offset, _, _) = $0 { return offset }
                preconditionFailure("Expected a removal")
            })
            let inserted = Set(difference.insertions.map {
                if case .insert(let offset, _, _) = $0 { return offset }
                preconditionFailure("Expected an insertion")
            })
            func offsets(_ characters: [Character], endingAt end: Int, excluding changes: Set<Int>) -> [Int] {
                var position = end - characters.reduce(0) { $0 + String($1).utf16.count }
                return characters.enumerated().compactMap { index, character in
                    defer { position += String(character).utf16.count }
                    return changes.contains(index) ? nil : position
                }
            }
            oldOffsets = Dictionary(uniqueKeysWithValues: zip(
                offsets(new, endingAt: suffixStart, excluding: inserted),
                offsets(old, endingAt: suffixStart + lengthDelta, excluding: removed)
            ))
        }

        func previousOffset(for position: Int) -> Int? {
            if position < prefix { return position }
            if position >= suffixStart { return position + lengthDelta }
            return oldOffsets[position]
        }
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
    private(set) var width: CGFloat = 0
    private var preferredWidth = minimumWidth
    private var input = ""
    private var maximumWidth: CGFloat = 0

    func baseline(for row: Int) -> CGFloat {
        Self.verticalPadding / 2 + CGFloat(row) * Self.lineHeight + transcript.rows[row].baseline
    }

    var insertionPoint: CGPoint? {
        guard let row = transcript.rows.last else { return nil }
        return CGPoint(x: Self.horizontalPadding / 2 + row.trailingX, y: baseline(for: transcript.rows.count - 1))
    }

    var size: CGSize? {
        guard width > 0, !transcript.rows.isEmpty else { return nil }
        return CGSize(width: width, height: CGFloat(transcript.rows.count) * Self.lineHeight + Self.verticalPadding)
    }

    mutating func update(_ text: String, maximumWidth: CGFloat, now: Date = Date()) -> Bool {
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
        _ = transcript.update(text, width: max(1, width - Self.horizontalPadding), now: now)
        return true
    }
}

struct RollingPreviewLines: View {
    let preview: OverlayPreview
    let animatesInk: Bool

    var body: some View {
        Group {
            if animatesInk {
                TimelineView(.animation(minimumInterval: 1.0 / 60)) { tick in
                    RollingPreviewInk(preview: preview, date: tick.date)
                }
            } else {
                RollingPreviewInk(preview: preview, date: nil)
            }
        }
        .padding(.horizontal, OverlayPreview.horizontalPadding / 2)
        .padding(.vertical, OverlayPreview.verticalPadding / 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(preview.transcript.rows.map(\.text).joined(separator: " "))
        .accessibilityIdentifier("OptionTalkLivePreview")
    }
}

struct RollingPreviewInk: View {
    let preview: OverlayPreview
    let date: Date?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let transcript = preview.transcript
        let height = OverlayPreview.lineHeight
        let width = max(1, preview.width - OverlayPreview.horizontalPadding)
        let shift = date.flatMap { transcript.scroll?.offset(at: $0) } ?? 0
        let stable = tone(stable: true)
        let partial = tone(stable: false)
        return Canvas { context, _ in
            if shift > 0, let scroll = transcript.scroll {
                context.withCGContext {
                    draw(scroll.outgoing, top: shift - height, color: scroll.stable ? stable : partial, in: $0)
                }
            }
            for (index, row) in transcript.rows.enumerated() {
                let top = CGFloat(index) * height + shift
                let color = transcript.stableRows.contains(row.id) ? stable : partial
                let transitions = date.map { time -> [(CGRect, RollingPreview.GlyphAppearance)] in
                    var edge: CGFloat = 0
                    return (transcript.inkByRow[row.id] ?? []).compactMap { glyph -> (CGRect, RollingPreview.GlyphAppearance)? in
                        let left = max(edge, min(width, glyph.bounds.lowerBound))
                        let right = max(left, min(width, glyph.bounds.upperBound))
                        edge = right
                        let appearance = RollingPreview.appearance(at: time, since: glyph.start)
                        guard appearance.blurRadius > 0, left < right else { return nil }
                        return (CGRect(x: left, y: top, width: right - left, height: height), appearance)
                    }
                } ?? []
                context.withCGContext { cg in
                    if !transitions.isEmpty {
                        cg.addRect(CGRect(x: 0, y: top, width: width, height: height))
                        cg.addRects(transitions.map(\.0))
                        cg.clip(using: .evenOdd)
                    }
                    draw(row, top: top, color: color, in: cg)
                }
                for (bounds, appearance) in transitions {
                    var glyph = context
                    glyph.clip(to: Path(bounds))
                    glyph.opacity = appearance.opacity
                    glyph.addFilter(.blur(radius: appearance.blurRadius))
                    glyph.drawLayer { layer in
                        layer.withCGContext { cg in
                            cg.clip(to: bounds)
                            draw(row, top: top, color: color, in: cg)
                        }
                    }
                }
            }
        }
        .frame(width: width, height: CGFloat(transcript.rows.count) * height)
        .clipped()
    }

    private func draw(_ row: RollingPreview.Row, top: CGFloat, color: CGColor, in cg: CGContext) {
        cg.saveGState()
        cg.translateBy(x: 0, y: top + row.baseline)
        cg.scaleBy(x: 1, y: -1)
        cg.textMatrix = .identity
        cg.textPosition = .zero
        cg.setFillColor(color)
        CTLineDraw(row.line, cg)
        cg.restoreGState()
    }

    private func tone(stable: Bool) -> CGColor {
        let increased = contrast == .increased
        let white: CGFloat
        if colorScheme == .dark {
            white = stable ? 1 : increased ? 0.91 : 0.81
        } else {
            white = stable ? 0.06 : increased ? 0.16 : 0.27
        }
        return CGColor(gray: white, alpha: 1)
    }
}
