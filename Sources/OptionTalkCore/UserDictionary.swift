import Foundation

public struct DictionaryEntry: Codable, Equatable, Identifiable {
    public let id: UUID
    public let spelling: String
    public let aliases: [String]

    public init(id: UUID = UUID(), spelling: String, aliases: [String]) {
        self.id = id
        self.spelling = spelling
        self.aliases = aliases
    }
}

public struct FinalTranscript: Equatable, Identifiable {
    public struct Correction: Equatable {
        public let entryID: UUID
        public let rawRange: NSRange
        public let correctedRange: NSRange
    }

    public let id = UUID()
    public let raw: String
    public let corrected: String
    public let corrections: [Correction]
}

public struct DictionaryIndex {
    private struct Node {
        var children: [Character: Int] = [:]
        var entry: DictionaryEntry?
    }

    private var nodes = [Node()]
    // A suffix must be a complete particle, followed by a boundary.
    private static let particles: Set<Substring> = [
        "은", "는", "이", "가", "을", "를", "에", "에서", "에게", "한테", "께", "께서", "로", "으로",
        "와", "과", "랑", "이랑", "하고", "의", "도", "만", "부터", "까지", "보다", "처럼", "마다",
        "이나", "나", "라도", "이라도", "이며", "이든", "든", "에서부터", "에서는", "에서도",
        "으로는", "으로도", "로는", "로도", "에게서", "에게는", "한테서", "한테는"
    ]

    public init(entries: [DictionaryEntry] = []) {
        for entry in entries {
            for alias in entry.aliases {
                var node = 0
                for character in alias {
                    if let child = nodes[node].children[character] {
                        node = child
                    } else {
                        let child = nodes.count
                        nodes.append(Node())
                        nodes[node].children[character] = child
                        node = child
                    }
                }
                nodes[node].entry = entry
            }
        }
    }

    public func apply(to raw: String) -> FinalTranscript {
        guard !nodes[0].children.isEmpty else {
            return FinalTranscript(raw: raw, corrected: raw, corrections: [])
        }
        var corrections: [FinalTranscript.Correction] = []
        var corrected = ""
        var copiedThrough = raw.startIndex
        var rawOffset = 0
        var delta = 0
        var start = raw.startIndex
        var boundary = true
        while start < raw.endIndex {
            let first = raw[start]
            if let firstNode = nodes[0].children[first], boundary || !Self.isWord(first) {
                var node = firstNode
                var last = first
                var end = raw.index(after: start)
                var match: (end: String.Index, entry: DictionaryEntry)?
                while true {
                    if let entry = nodes[node].entry, !Self.isWord(last) || Self.endsWord(in: raw, at: end) {
                        match = (end, entry)
                    }
                    guard end < raw.endIndex, let child = nodes[node].children[raw[end]] else { break }
                    node = child
                    last = raw[end]
                    raw.formIndex(after: &end)
                }
                if let match {
                    let alias = raw[start..<match.end]
                    let length = alias.utf16.count
                    let spelling = match.entry.spelling
                    if !alias.utf8.elementsEqual(spelling.utf8) {
                        let replacementLength = spelling.utf16.count
                        corrected += raw[copiedThrough..<start]
                        corrected += spelling
                        corrections.append(.init(
                            entryID: match.entry.id,
                            rawRange: NSRange(location: rawOffset, length: length),
                            correctedRange: NSRange(location: rawOffset + delta, length: replacementLength)
                        ))
                        delta += replacementLength - length
                        copiedThrough = match.end
                    }
                    rawOffset += length
                    start = match.end
                    boundary = !Self.isWord(raw[raw.index(before: start)])
                    continue
                }
            }
            boundary = !Self.isWord(first)
            rawOffset += first.utf16.count
            raw.formIndex(after: &start)
        }
        guard !corrections.isEmpty else { return FinalTranscript(raw: raw, corrected: raw, corrections: []) }
        corrected += raw[copiedThrough...]
        return FinalTranscript(raw: raw, corrected: corrected, corrections: corrections)
    }

    private static func endsWord(in text: String, at index: String.Index) -> Bool {
        var end = index
        for length in 0...4 {
            if end == text.endIndex || !isWord(text[end]) {
                return length == 0 || particles.contains(text[index..<end])
            }
            guard text[end].unicodeScalars.allSatisfy({ (0xAC00...0xD7A3).contains($0.value) }) else { return false }
            text.formIndex(after: &end)
        }
        return false
    }

    private static func isWord(_ character: Character) -> Bool {
        character.unicodeScalars.contains {
            switch $0.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
                 .decimalNumber, .letterNumber, .otherNumber, .nonspacingMark, .spacingMark,
                 .enclosingMark, .connectorPunctuation, .format:
                return true
            default: return false
            }
        }
    }
}
