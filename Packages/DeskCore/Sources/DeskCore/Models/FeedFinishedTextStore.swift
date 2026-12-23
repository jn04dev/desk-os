import Foundation

/// Every input the styled text of one finished Feed message depends on. Two messages with equal keys
/// look the same and are equally tall at the same width.
public struct FeedTextKey: Hashable, Sendable {
    public let text: String
    public let fontSize: Double
    /// Desk has one dark and one light palette, so this stands for the text colour.
    public let isDark: Bool
    /// The iOS Bold Text setting, which can change the system font's weight.
    public let isBoldText: Bool

    public init(text: String, fontSize: Double, isDark: Bool, isBoldText: Bool = false) {
        self.text = text
        self.fontSize = fontSize
        self.isDark = isDark
        self.isBoldText = isBoldText
    }
}

/// The styled text of one finished Feed message and the sizes it has been measured at. Any number of
/// text views can show it at once: `attributed` is immutable and its height depends only on the width.
@MainActor
public final class FeedFinishedText {
    public let attributed: NSAttributedString
    private var sizes = FeedTextHeightCache()

    init(_ built: NSAttributedString) {
        // `copy()` freezes the mutable string the views build.
        attributed = built.copy() as? NSAttributedString ?? built
    }

    /// The size at `width` (nil: unconstrained), calling `measure` only for a width not known yet.
    public func size(width: Double?, measure: (Double?) -> FeedTextSize) -> FeedTextSize {
        sizes.size(width: width, measure: measure)
    }

    public var measuredWidthCount: Int { sizes.count }
}

/// Finished Feed messages, shared by every Feed text view, so returning to a Space neither parses,
/// styles nor measures its messages again (a Space switch drops all of its rows).
///
/// It holds private Space text: `DeskStore` empties it whenever private Spaces lock and on unpair.
@MainActor
public final class FeedFinishedTextStore {
    /// Ten full Spaces (the client keeps 8 full feeds of at most 150 items, about 144 of them
    /// messages). With room for fewer rows than one round through the Spaces needs, a round evicts
    /// every row just before it is wanted again, so the store would never hit.
    public static let defaultMaxEntries = 1600
    /// UTF-8 bytes of message text; the styled text takes several times that in memory.
    public static let defaultMaxTextBytes = 4 * 1024 * 1024

    public static let shared = FeedFinishedTextStore()

    private let cache: BoundedLRUCache<FeedTextKey, FeedFinishedText>

    public init(maxEntries: Int = defaultMaxEntries, maxTextBytes: Int = defaultMaxTextBytes) {
        cache = BoundedLRUCache(maxEntries: maxEntries, maxTotalCost: maxTextBytes)
    }

    /// The finished text for `key`, calling `build` only when the store does not hold it.
    public func text(for key: FeedTextKey, build: () -> NSAttributedString) -> FeedFinishedText {
        cache.getOrInsert(key, cost: key.text.utf8.count) {
            FeedFinishedText(build())
        }
    }

    public func removeAll() {
        cache.removeAll()
    }

    public var stats: BoundedLRUCacheStats { cache.stats }
}
