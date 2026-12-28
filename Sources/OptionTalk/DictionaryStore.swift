import Combine
import Foundation
import OptionTalkCore

@MainActor final class DictionaryStore: ObservableObject {
    enum Validation: String, LocalizedError {
        case blankSpelling, blankAlias, multiline, duplicateID, duplicateSpelling, duplicateAlias, conflictingAlias
        var errorDescription: String? { L10n.text("dictionary.error.\(rawValue)") }
    }

    static let localURL = URL.applicationSupportDirectory.appending(path: "Blaaa/UserDictionary.json")
    @Published private(set) var entries: [DictionaryEntry] = []
    private(set) var index = DictionaryIndex()
    private(set) var loadError: String?
    private let url: URL?

    init(url: URL?) {
        self.url = url
        guard let url else { return }
        do {
            let loaded = try JSONDecoder().decode([DictionaryEntry].self, from: Data(contentsOf: url))
            try Self.validate(loaded)
            index = DictionaryIndex(entries: loaded)
            entries = loaded
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return
        } catch {
            loadError = L10n.text("dictionary.error.load")
        }
    }

    func save(_ entry: DictionaryEntry) throws {
        var updated = entries
        if let position = updated.firstIndex(where: { $0.id == entry.id }) {
            updated[position] = entry
        } else {
            updated.append(entry)
        }
        try persist(updated)
    }

    func remove(id: UUID) throws {
        try persist(entries.filter { $0.id != id })
    }

    private func persist(_ updated: [DictionaryEntry]) throws {
        if let loadError { throw TalkError(loadError) }
        try Self.validate(updated)
        let lookup = DictionaryIndex(entries: updated)
        if let url {
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(updated).write(to: url, options: .atomic)
            } catch {
                throw TalkError(L10n.text("dictionary.error.save"))
            }
        }
        index = lookup
        entries = updated
    }

    private static func validate(_ entries: [DictionaryEntry]) throws {
        var ids = Set<UUID>()
        var spellings = Set<String>()
        var aliases = Set<String>()
        for entry in entries {
            guard ids.insert(entry.id).inserted else { throw Validation.duplicateID }
            guard !entry.spelling.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Validation.blankSpelling }
            guard spellings.insert(entry.spelling).inserted else { throw Validation.duplicateSpelling }
            guard !entry.aliases.isEmpty, entry.aliases.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
                throw Validation.blankAlias
            }
            guard ([entry.spelling] + entry.aliases).allSatisfy({ $0.rangeOfCharacter(from: .newlines) == nil }) else {
                throw Validation.multiline
            }
            let unique = Set(entry.aliases)
            guard unique.count == entry.aliases.count else { throw Validation.duplicateAlias }
            guard aliases.isDisjoint(with: unique) else { throw Validation.conflictingAlias }
            aliases.formUnion(unique)
        }
    }
}
