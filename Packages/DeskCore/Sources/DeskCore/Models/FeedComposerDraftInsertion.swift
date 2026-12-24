import Foundation

/// Pure formatting helpers for inserting clicked reference codes and dropped file paths
/// into a Space's Feed composer draft. Never reads file contents.
public enum FeedComposerDraftInsertion {
    /// Appends a clicked project reference code (e.g. `JND-143`) to `draft` with a trailing `": "`
    /// so the user can dictate or type immediately and chain multiple codes cleanly.
    public static func appendReferenceCode(_ code: String, to draft: String) -> String {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return draft }
        if draft.isEmpty || draft.last?.isWhitespace == true {
            return draft + "\(trimmed): "
        }
        return draft + " \(trimmed): "
    }

    /// Appends local file URL paths to `draft` without reading or embedding file contents.
    /// Non-file URLs and empty paths are ignored.
    public static func appendFilePaths(_ urls: [URL], to draft: String) -> String {
        let paths = urls.compactMap { url -> String? in
            guard url.isFileURL else { return nil }
            let path = url.path
            return path.isEmpty ? nil : path
        }
        guard !paths.isEmpty else { return draft }

        let formatted = paths.joined(separator: "\n")
        if draft.isEmpty || draft.last?.isWhitespace == true {
            return draft + formatted
        }
        let separator = paths.count == 1 ? " " : "\n"
        return draft + separator + formatted
    }
}
