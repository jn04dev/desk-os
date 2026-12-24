import Foundation

/// One matched Linear or ask-jake reference code inside Feed message text.
public struct FeedReferenceCodeMatch: Equatable, Sendable {
    public let code: String
    public let utf16Range: NSRange

    public init(code: String, utf16Range: NSRange) {
        self.code = code
        self.utf16Range = utf16Range
    }
}

/// Pure, platform-agnostic detection of Linear and ask-jake project reference codes in Feed text.
///
/// Matches known uppercase prefixes (`JND`, `PAT`, `OD`, `BI`, `FMR`, `MGH`, `VG`, `FLR` with 1-5 digits,
/// or `J` with 2-5 digits) while rejecting matches inside words, filenames, branch slugs, paths, URLs,
/// or ranges already covered by `.link` attributes or fenced code blocks.
public enum FeedReferenceCodeRules {
    /// Shared `NSAttributedString.Key` raw value used by macOS and iOS selectable Feed views.
    public static let attributeKeyName = "deskReferenceCode"

    // Case-sensitive match for known ticket/card prefixes only.
    private static let regex: NSRegularExpression = {
        // Known prefixes with 1-5 digits, or ask-jake J- cards with 2-5 digits.
        let pattern = #"(?:(?:JND|PAT|OD|BI|FMR|MGH|VG|FLR)-[0-9]{1,5}|J-[0-9]{2,5})"#
        return try! NSRegularExpression(pattern: pattern, options: [])
    }()

    /// Finds all standalone reference codes in `text`, skipping any match that overlaps `excludingRanges`
    /// (such as `.link` attribute ranges or fenced code block ranges).
    public static func matches(
        in text: String,
        excludingRanges: [NSRange] = []
    ) -> [FeedReferenceCodeMatch] {
        let nsText = text as NSString
        let fullLength = nsText.length
        guard fullLength > 0 else { return [] }

        let activeExclusions = excludingRanges.filter { $0.length > 0 }
        let fullRange = NSRange(location: 0, length: fullLength)
        let rawMatches = regex.matches(in: text, options: [], range: fullRange)
        guard !rawMatches.isEmpty else { return [] }

        var results: [FeedReferenceCodeMatch] = []
        results.reserveCapacity(rawMatches.count)

        for result in rawMatches {
            let matchRange = result.range
            guard matchRange.location != NSNotFound, matchRange.length > 0 else { continue }
            if overlapsAny(matchRange, in: activeExclusions) { continue }
            guard hasValidLeadingBoundary(before: matchRange.location, in: nsText) else { continue }
            guard hasValidTrailingBoundary(after: NSMaxRange(matchRange), in: nsText) else { continue }
            results.append(FeedReferenceCodeMatch(
                code: nsText.substring(with: matchRange),
                utf16Range: matchRange
            ))
        }
        return results
    }

    private static func overlapsAny(_ range: NSRange, in exclusions: [NSRange]) -> Bool {
        for excluded in exclusions {
            if NSIntersectionRange(range, excluded).length > 0 {
                return true
            }
        }
        return false
    }

    private static func hasValidLeadingBoundary(before index: Int, in text: NSString) -> Bool {
        guard index > 0 else { return true }
        let prev = text.character(at: index - 1)
        if isWordOrIdentifierChar(prev) { return false }
        switch prev {
        case 0x2F, // /
             0x5C, // \
             0x2D, // -
             0x2E, // .
             0x40, // @
             0x3A, // :
             0x23, // #
             0x3F, // ?
             0x3D, // =
             0x26, // &
             0x25, // %
             0x7E, // ~
             0x2B: // +
            return false
        default:
            return true
        }
    }

    private static func hasValidTrailingBoundary(after index: Int, in text: NSString) -> Bool {
        guard index < text.length else { return true }
        let next = text.character(at: index)
        if isWordOrIdentifierChar(next) { return false }
        switch next {
        case 0x2F, // /
             0x5C, // \
             0x40, // @
             0x3D, // =
             0x26, // &
             0x25, // %
             0x2B: // +
            return false
        case 0x2E: // . (allow sentence period, reject filename/version like JND-143.md or JND-143.1)
            if index + 1 < text.length {
                let afterDot = text.character(at: index + 1)
                if isWordOrIdentifierChar(afterDot) { return false }
            }
            return true
        case 0x2D: // - (reject slug/branch like JND-143-fix or JND-143--2)
            if index + 1 < text.length {
                let afterDash = text.character(at: index + 1)
                if isWordOrIdentifierChar(afterDash) || afterDash == 0x2D { return false }
            }
            return true
        case 0x3A: // : (allow "JND-143: text", reject "JND-143://...")
            if index + 1 < text.length, text.character(at: index + 1) == 0x2F {
                return false
            }
            return true
        default:
            return true
        }
    }

    private static func isWordOrIdentifierChar(_ unit: unichar) -> Bool {
        if unit == 0x5F { return true } // _
        if (0x30...0x39).contains(unit) { return true } // 0-9
        if (0x41...0x5A).contains(unit) { return true } // A-Z
        if (0x61...0x7A).contains(unit) { return true } // a-z
        if unit >= 0x80, let scalar = UnicodeScalar(unit) {
            return CharacterSet.alphanumerics.contains(scalar)
        }
        return false
    }
}
