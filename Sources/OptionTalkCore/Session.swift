import Foundation

public enum OptionSide: String, CaseIterable {
    case left, right
    public var keyCode: Int { self == .left ? 58 : 61 }
    public var deviceMask: UInt64 { self == .left ? 0x20 : 0x40 }
    public var label: String { self == .left ? "왼쪽 Option" : "오른쪽 Option" }
    public var badge: String { self == .left ? "L ⌥" : "R ⌥" }
}

public struct OptionKeyGate {
    public let side: OptionSide
    public private(set) var held = false
    public init(side: OptionSide = .left) { self.side = side }
    /// NX_DEVICELALTKEYMASK / NX_DEVICERALTKEYMASK remain distinct while both Options are held.
    public mutating func flagsChanged(keyCode: Int, rawFlags: UInt64) -> Bool? {
        guard keyCode == side.keyCode else { return nil }
        let deviceBits = rawFlags & 0x60
        // Some event sources omit device bits. Only a selected-key event may use aggregate Option.
        let down = deviceBits == 0 ? rawFlags & 0x80000 != 0 : rawFlags & side.deviceMask != 0
        guard down != held else { return nil }
        held = down
        return down
    }
    public mutating func reset() { held = false }
}

public struct OptionReleaseWatchdog {
    private var pressedAt: TimeInterval = 0
    private var missingSamples = 0
    private var confirmedDown = false
    public init() {}
    public mutating func pressed(at time: TimeInterval) { pressedAt = time; missingSamples = 0; confirmedDown = false }
    public mutating func reset() { pressedAt = 0; missingSamples = 0; confirmedDown = false }
    /// A single stale keyState sample must never end a new session. Require both signals absent.
    public mutating func detectedRelease(held: Bool, keyDown: Bool, rawFlags: UInt64, side: OptionSide, time: TimeInterval) -> Bool {
        guard held, time - pressedAt >= 0.35 else { missingSamples = 0; return false }
        let deviceBits = rawFlags & 0x60
        let flagsDown = deviceBits == 0 ? rawFlags & 0x80000 != 0 : rawFlags & side.deviceMask != 0
        guard !keyDown && !flagsDown else { confirmedDown = true; missingSamples = 0; return false }
        // A source that has never reflected this press cannot prove a release. Trust flagsChanged.
        guard confirmedDown else { return false }
        missingSamples += 1
        return missingSamples >= 3
    }
}

public struct SessionMachine {
    public enum PreparationOutcome: Equatable { case ready, stale, keyReleased }
    public enum Phase: Equatable { case idle, preparing(UUID), recording(UUID), processing(UUID) }
    public private(set) var phase: Phase = .idle
    public init() {}
    public var id: UUID? {
        switch phase { case .idle: return nil; case .preparing(let id), .recording(let id), .processing(let id): return id }
    }
    public mutating func begin() -> UUID? {
        guard phase == .idle else { return nil }
        let id = UUID(); phase = .preparing(id); return id
    }
    public mutating func ready(_ id: UUID) -> Bool {
        guard phase == .preparing(id) else { return false }; phase = .recording(id); return true
    }
    public mutating func completePreparation(_ id: UUID, keyHeld: Bool) -> PreparationOutcome {
        guard phase == .preparing(id) else { return .stale }
        guard keyHeld else { return .keyReleased }
        phase = .recording(id); return .ready
    }
    public mutating func release() -> UUID? {
        switch phase {
        case .recording(let id): phase = .processing(id); return id
        case .preparing: phase = .idle; return nil
        default: return nil
        }
    }
    public mutating func finish(_ id: UUID) -> Bool {
        guard self.id == id else { return false }; phase = .idle; return true
    }
    public mutating func cancel() { phase = .idle }
}

public struct TargetFingerprint: Equatable {
    public let pid: Int32
    public let element: String
    public let window: String
    public let value: String
    public let location: Int
    public let length: Int
    public let secure: Bool
    public let editable: Bool
    public init(pid: Int32, element: String, window: String, value: String, location: Int, length: Int, secure: Bool, editable: Bool) {
        self.pid = pid; self.element = element; self.window = window; self.value = value
        self.location = location; self.length = length; self.secure = secure; self.editable = editable
    }
}
public enum InsertionPolicy {
    public static func standardPasteMenu(title: String, identifier: String?, key: String?, modifiers: Int?, enabled: Bool, inEdit: Bool, localizedPaste: String) -> Bool {
        let names: Set<String> = ["Paste", "붙여넣기", localizedPaste]
        guard enabled, inEdit, names.contains(title), key == "v", modifiers == 0 else { return false }
        guard let identifier, !identifier.isEmpty else { return true }
        return ["paste", "paste:", "NSPaste", "NSPasteMenuItem"].contains(identifier)
    }

    public static func pasteFirst(allowed: Bool, web: Bool, bundleID: String?) -> Bool {
        allowed // General dictation always prefers the menu/paste transaction when permitted.
    }
    /// Only canonical line terminators may differ; all content and its position must match.
    public static func confirms(expected: String, actual: String?) -> Bool {
        guard let actual else { return false }
        func canonical(_ value: String) -> String {
            value.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        }
        return canonical(expected).utf16.elementsEqual(canonical(actual).utf16)
    }

    public static func editableField(enabled: Bool?, textRole: Bool, writable: Bool) -> Bool {
        enabled != false && textRole && writable
    }
    public static func permits(original: TargetFingerprint, current: TargetFingerprint, invalidated: Bool, text: String) -> Bool {
        !invalidated && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !original.secure && !current.secure && original.editable && current.editable && original == current &&
        original.value.utf16.elementsEqual(current.value.utf16) &&
        original.location >= 0 && original.length >= 0 && original.location <= original.value.utf16.count &&
        original.length <= original.value.utf16.count - original.location
    }
    public static func shouldRestoreClipboard(ownedChange: Int, currentChange: Int) -> Bool { ownedChange == currentChange }
}

public struct Transcript {
    public private(set) var finalized = ""
    public private(set) var partial = ""
    public init() {}
    public mutating func accept(_ text: String, isFinal: Bool) {
        if isFinal { finalized += text; partial = "" } else { partial = text }
    }
    public var display: String { finalized + partial }
}

public enum MenuPasteTransport {
    public enum Discovery<Node> { case candidate(Node), unavailable, stopped }
    public enum Issuance: Equatable { case stopped, menuIssued, menuUncertain, keyIssued }
    public struct Attributes<Node> {
        public let role: String, title: String
        public let identifier: String?, key: String?
        public let modifiers: Int?
        public let enabled: Bool
        public let children: [Node]
        public init(role: String, title: String, identifier: String? = nil, key: String? = nil, modifiers: Int? = nil, enabled: Bool = false, children: [Node] = []) {
            self.role = role; self.title = title; self.identifier = identifier; self.key = key
            self.modifiers = modifiers; self.enabled = enabled; self.children = children
        }
    }
    @MainActor public static func find<Node>(root: Node?, editNames: Set<String>, localizedPaste: String,
        safe: () -> Bool, withinBudget: () -> Bool, read: (Node) -> Attributes<Node>) -> Discovery<Node> {
        guard safe() else { return .stopped }
        guard let root else { return .unavailable }
        var queue: [(Node, Bool)] = [(root, false)], matches: [Node] = []
        var visited = 0
        while let (node, inEdit) = queue.popLast() {
            guard withinBudget(), visited < 200 else { return .stopped }
            visited += 1
            let a = read(node)
            let edit = inEdit || (a.role == "AXMenuBarItem" && editNames.contains(a.title))
            if a.role == "AXMenuItem", InsertionPolicy.standardPasteMenu(title: a.title, identifier: a.identifier,
                key: a.key, modifiers: a.modifiers, enabled: a.enabled, inEdit: inEdit, localizedPaste: localizedPaste) { matches.append(node) }
            if a.role == "AXMenuBarItem" && !edit { continue }
            // A submenu beneath another action is not standard Edit > Paste.
            if a.role == "AXMenuItem" { continue }
            queue.append(contentsOf: a.children.map { ($0, edit) })
        }
        guard withinBudget(), safe(), matches.count <= 1 else { return .stopped }
        return matches.first.map { .candidate($0) } ?? .unavailable
    }
    @MainActor public static func issue<Node>(discover: () -> Discovery<Node>, safe: () -> Bool,
        ownsClipboard: () -> Bool, canKey: () -> Bool, press: (Node) -> Bool, key: () -> Void) -> Issuance {
        guard safe(), ownsClipboard() else { return .stopped }
        let selection = discover()
        guard safe(), ownsClipboard() else { return .stopped }
        switch selection {
        case .stopped: return .stopped
        case .candidate(let node):
            return press(node) ? .menuIssued : .menuUncertain
        case .unavailable:
            guard canKey(), safe(), ownsClipboard() else { return .stopped }
            key(); return .keyIssued
        }
    }
}
