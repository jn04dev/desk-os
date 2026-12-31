import Foundation

public struct TerminalAccessoryItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let label: String
    public let accessibilityLabel: String
    public let key: TerminalAllowedKey
    public let isEmphasized: Bool

    public init(
        id: String? = nil,
        label: String,
        accessibilityLabel: String? = nil,
        key: TerminalAllowedKey,
        isEmphasized: Bool = false
    ) {
        self.id = id ?? key.rawValue
        self.label = label
        self.accessibilityLabel = accessibilityLabel ?? label
        self.key = key
        self.isEmphasized = isEmphasized
    }
}

public struct TerminalDispatchChunk: Equatable, Sendable {
    public let text: String?
    public let keys: [TerminalAllowedKey]

    public init(text: String? = nil, keys: [TerminalAllowedKey] = []) {
        self.text = text
        self.keys = keys
    }

    public var isEmpty: Bool {
        (text?.isEmpty ?? true) && keys.isEmpty
    }
}

/// Maps interactive iOS SwiftTerm keyboard bytes and accessory toolbar buttons to Desk v2's
/// strict `TerminalAllowedKey` + sanitized `text` contract.
public enum TerminalKeyCatalog {
    public static let accessoryItems: [TerminalAccessoryItem] = [
        TerminalAccessoryItem(label: "Esc", accessibilityLabel: "Escape", key: .esc),
        TerminalAccessoryItem(label: "Tab", accessibilityLabel: "Tab", key: .tab),
        TerminalAccessoryItem(label: "⇧Tab", accessibilityLabel: "Shift Tab", key: .shiftTab),
        TerminalAccessoryItem(label: "^C", accessibilityLabel: "Control C", key: .ctrlC, isEmphasized: true),
        TerminalAccessoryItem(label: "↑", accessibilityLabel: "Up Arrow", key: .up),
        TerminalAccessoryItem(label: "↓", accessibilityLabel: "Down Arrow", key: .down),
        TerminalAccessoryItem(label: "←", accessibilityLabel: "Left Arrow", key: .left),
        TerminalAccessoryItem(label: "→", accessibilityLabel: "Right Arrow", key: .right),
        TerminalAccessoryItem(label: "1", key: .one),
        TerminalAccessoryItem(label: "2", key: .two),
        TerminalAccessoryItem(label: "3", key: .three),
        TerminalAccessoryItem(label: "Y", accessibilityLabel: "Yes", key: .y),
        TerminalAccessoryItem(label: "N", accessibilityLabel: "No", key: .n),
        TerminalAccessoryItem(label: "⌫", accessibilityLabel: "Backspace", key: .backspace),
        TerminalAccessoryItem(label: "↵", accessibilityLabel: "Enter", key: .enter, isEmphasized: true),
    ]

    /// For a plain terminal: the control keys of a shell, which an on-screen keyboard does not have, in place of the
    /// answers to an agent (JND-218).
    public static let shellAccessoryItems: [TerminalAccessoryItem] = {
        let answers: Set<TerminalAllowedKey> = [.one, .two, .three, .y, .n]
        var items = accessoryItems.filter { !answers.contains($0.key) }
        let afterControlC = items.firstIndex { $0.key == .ctrlC }.map { $0 + 1 } ?? items.endIndex
        items.insert(contentsOf: [
            TerminalAccessoryItem(label: "^D", accessibilityLabel: "Control D", key: .ctrlD),
            TerminalAccessoryItem(label: "^Z", accessibilityLabel: "Control Z", key: .ctrlZ),
        ], at: afterControlC)
        return items
    }()

    /// Translates raw VT100/UTF-8 bytes emitted by SwiftTerm's `TerminalViewDelegate.send(source:data:)`
    /// into safe Desk v2 `TerminalInputRequest` chunks (splitting plain printable text vs allowlisted control keys).
    public static func translateTerminalBytes(_ bytes: [UInt8]) -> [TerminalDispatchChunk] {
        guard !bytes.isEmpty else { return [] }

        var chunks: [TerminalDispatchChunk] = []
        var textBuffer: [UInt8] = []
        var keyBuffer: [TerminalAllowedKey] = []

        func flushText() {
            guard !textBuffer.isEmpty else { return }
            if let str = String(bytes: textBuffer, encoding: .utf8), !str.isEmpty {
                chunks.append(TerminalDispatchChunk(text: str, keys: []))
            }
            textBuffer.removeAll(keepingCapacity: true)
        }

        func flushKeys() {
            guard !keyBuffer.isEmpty else { return }
            chunks.append(TerminalDispatchChunk(text: nil, keys: keyBuffer))
            keyBuffer.removeAll(keepingCapacity: true)
        }

        func pushKey(_ key: TerminalAllowedKey) {
            flushText()
            keyBuffer.append(key)
        }

        var i = 0
        while i < bytes.count {
            let b = bytes[i]

            // Check ANSI CSI escape sequences (ESC [ ...)
            if b == 0x1B {
                if i + 1 < bytes.count && bytes[i + 1] == 0x5B { // ESC [
                    if i + 2 < bytes.count {
                        switch bytes[i + 2] {
                        case 0x41: pushKey(.up); i += 3; continue       // A
                        case 0x42: pushKey(.down); i += 3; continue     // B
                        case 0x43: pushKey(.right); i += 3; continue    // C
                        case 0x44: pushKey(.left); i += 3; continue     // D
                        case 0x5A: pushKey(.shiftTab); i += 3; continue // Z
                        default:
                            // Swallow unsupported CSI sequence (`ESC [ <0x20..0x3F>* <0x40..0x7E>`) cleanly
                            var j = i + 2
                            while j < bytes.count && bytes[j] >= 0x20 && bytes[j] <= 0x3F {
                                j += 1
                            }
                            if j < bytes.count && bytes[j] >= 0x40 && bytes[j] <= 0x7E {
                                i = j + 1
                                continue
                            }
                        }
                    }
                }
                if i + 2 < bytes.count && bytes[i + 1] == 0x4F { // ESC O (application cursor mode)
                    switch bytes[i + 2] {
                    case 0x41: pushKey(.up); i += 3; continue
                    case 0x42: pushKey(.down); i += 3; continue
                    case 0x43: pushKey(.right); i += 3; continue
                    case 0x44: pushKey(.left); i += 3; continue
                    default: break
                    }
                }
                pushKey(.esc)
                i += 1
                continue
            }

            switch b {
            case 0x0D, 0x0A: // CR / LF
                pushKey(.enter)
            case 0x09: // Tab
                pushKey(.tab)
            case 0x7F, 0x08: // DEL / BS
                pushKey(.backspace)
            case 0x03: // Ctrl+C
                pushKey(.ctrlC)
            case 0x04: // Ctrl+D
                pushKey(.ctrlD)
            case 0x1A: // Ctrl+Z
                pushKey(.ctrlZ)
            default:
                // Refuse other C0 control bytes (< 0x20) to match Desk v2 `refuseControlChars`
                if b >= 0x20 {
                    flushKeys()
                    textBuffer.append(b)
                }
            }
            i += 1
        }

        flushText()
        flushKeys()
        return chunks
    }
}
