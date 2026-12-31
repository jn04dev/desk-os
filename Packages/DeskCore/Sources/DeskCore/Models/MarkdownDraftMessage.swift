import Foundation

/// A message an agent wrote for the user to send somewhere else (JND-225): a fenced block whose tag names
/// a channel, as in ```` ```whatsapp Caroline ````. Both apps show it as a card with a Copy button.
public struct MarkdownDraftMessage: Equatable, Sendable {
    public enum Channel: String, CaseIterable, Sendable {
        case message, draft, whatsapp, email, sms, teams

        var title: String {
            switch self {
            case .message, .draft: return "Draft message"
            case .whatsapp: return "WhatsApp draft"
            case .email: return "Email draft"
            case .sms: return "SMS draft"
            case .teams: return "Teams draft"
            }
        }
    }

    public let channel: Channel
    /// What follows the tag: whom the message is for.
    public let recipient: String?
    /// The message without Markdown. The card shows exactly this and Copy copies exactly this.
    public let text: String

    /// Nil when the fence's info string does not start with a channel, so the block is code.
    init?(infoString: String, source: String) {
        let words = infoString.split(maxSplits: 1, whereSeparator: { $0 == " " || $0 == "\t" })
        guard let tag = words.first, let channel = Channel(rawValue: tag.lowercased()) else { return nil }
        self.channel = channel
        recipient = words.count > 1 ? words[1].trimmingCharacters(in: .whitespaces) : nil
        text = MarkdownPlainText.text(from: source)
    }

    /// "WhatsApp draft · Caroline", or "WhatsApp draft" when nobody is named.
    public var title: String {
        recipient.map { "\(channel.title) · \($0)" } ?? channel.title
    }
}
