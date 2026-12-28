import Foundation

public enum ArtifactExportError: Error, LocalizedError, Equatable, Sendable {
    case unavailable(String)
    case invalidImageData

    public var errorDescription: String? {
        switch self {
        case .unavailable(let message):
            return message
        case .invalidImageData:
            return "Could not decode image data for sharing."
        }
    }
}

/// Platform-agnostic artifact file exporter for native iOS Share Sheet and macOS Share / Save Copy.
/// Writes sanitized named files into a private `0700` temporary subdirectory and prunes stale exports.
public enum DeskArtifactExporter {
    private static let rootDirectoryName = "desk-shared-artifacts"
    private static let staleRetentionSeconds: TimeInterval = 15 * 60

    public static func baseTemporaryDirectory(fileManager: FileManager = .default) -> URL {
        fileManager.temporaryDirectory.appendingPathComponent(rootDirectoryName, isDirectory: true)
    }

    /// Exports a loaded `ArtifactContentResponse` to a clean, sanitized named temporary file.
    public static func exportToTemporaryFile(
        artifact: ArtifactPreview?,
        response: ArtifactContentResponse,
        fileManager: FileManager = .default,
        rootDirectory: URL? = nil
    ) throws -> URL {
        guard response.ok else {
            throw ArtifactExportError.unavailable(response.error ?? "Artifact content is unavailable.")
        }

        let (payload, resolvedExtension) = try resolvePayloadAndExtension(artifact: artifact, response: response)
        let filename = sanitizedFilename(
            relativePath: artifact?.relativePath,
            title: artifact?.title ?? response.title,
            defaultExtension: resolvedExtension
        )

        return try writePrivately(payload, named: filename, fileManager: fileManager, rootDirectory: rootDirectory)
    }

    /// Exports a formatted Markdown feed block snippet to a sanitized private `0600` temporary `.md` file.
    /// Lives inside the same temporary directory scrubbed by `cleanupAll()` on privacy lock.
    public static func exportMarkdownSnippet(
        title: String,
        markdown: String,
        fileManager: FileManager = .default,
        rootDirectory: URL? = nil
    ) throws -> URL {
        let trimmed = markdown.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw ArtifactExportError.unavailable("Snippet content is empty.")
        }

        let filename = sanitizedFilename(
            relativePath: nil,
            title: title,
            defaultExtension: "md"
        )
        let payload = Data((markdown.hasSuffix("\n") ? markdown : markdown + "\n").utf8)
        return try writePrivately(payload, named: filename, fileManager: fileManager, rootDirectory: rootDirectory)
    }

    /// Exports the picture of a table as `Desk-Table-YYYYMMDD-HHMMSS.png`, beside the other private exports.
    public static func exportTableImage(
        _ png: Data,
        now: Date = Date(),
        timeZone: TimeZone = .current,
        fileManager: FileManager = .default,
        rootDirectory: URL? = nil
    ) throws -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return try writePrivately(
            png,
            named: "Desk-Table-\(formatter.string(from: now)).png",
            fileManager: fileManager,
            rootDirectory: rootDirectory
        )
    }

    /// Removes all exported temporary artifact files (called when private local Spaces auto-lock).
    public static func cleanupAll(
        fileManager: FileManager = .default,
        rootDirectory: URL? = nil
    ) {
        let root = rootDirectory ?? baseTemporaryDirectory(fileManager: fileManager)
        try? fileManager.removeItem(at: root)
    }

    /// Produces a safe single-component filename guaranteed to carry an appropriate extension.
    public static func sanitizedFilename(
        relativePath: String?,
        title: String,
        defaultExtension: String
    ) -> String {
        let rawCandidate: String = {
            if let rel = relativePath?.trimmingCharacters(in: .whitespacesAndNewlines), !rel.isEmpty {
                let last = rel.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
                if !last.isEmpty { return last }
            }
            return title.trimmingCharacters(in: .whitespacesAndNewlines)
        }()

        // Strip control characters and path-unsafe separators; collapse whitespace cleanly.
        let filteredScalars = rawCandidate.unicodeScalars.map { scalar -> Character in
            if scalar.value < 0x20 || scalar.value == 0x7F {
                return " "
            }
            switch scalar {
            case "/", "\\", ":", "*", "?", "\"", "<", ">", "|":
                return "-"
            default:
                return Character(scalar)
            }
        }
        var clean = String(filteredScalars)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))

        if clean.isEmpty {
            clean = "Desk-Artifact"
        }

        let ext = defaultExtension.trimmingCharacters(in: CharacterSet(charactersIn: ". ")).lowercased()
        if !ext.isEmpty {
            let currentExt = (clean as NSString).pathExtension.lowercased()
            let allowedTextExts: Set<String> = ["md", "markdown", "txt", "json", "yaml", "yml", "csv", "log"]
            let allowedHtmlExts: Set<String> = ["html", "htm"]
            let allowedImageExts: Set<String> = ["png", "jpg", "jpeg", "webp", "gif", "svg"]

            let matchesKind: Bool = {
                if ext == "md" { return allowedTextExts.contains(currentExt) }
                if ext == "html" { return allowedHtmlExts.contains(currentExt) }
                if allowedImageExts.contains(ext) { return currentExt == ext || (ext == "jpg" && currentExt == "jpeg") }
                return currentExt == ext
            }()

            if !matchesKind {
                let stem = currentExt.isEmpty ? clean : (clean as NSString).deletingPathExtension
                let safeStem = stem.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
                clean = "\(safeStem.isEmpty ? "Desk-Artifact" : safeStem).\(ext)"
            }
        }

        // Cap filename length cleanly while preserving extension.
        if clean.count > 120 {
            let fileExt = (clean as NSString).pathExtension
            let stem = (clean as NSString).deletingPathExtension
            let maxStem = max(12, 120 - fileExt.count - (fileExt.isEmpty ? 0 : 1))
            let truncated = String(stem.prefix(maxStem)).trimmingCharacters(in: CharacterSet(charactersIn: ". "))
            clean = fileExt.isEmpty ? truncated : "\(truncated).\(fileExt)"
        }

        return clean
    }

    // MARK: - Private Helpers

    /// Writes one `0600` file into a new `0700` folder of its own and prunes stale exports.
    private static func writePrivately(
        _ payload: Data,
        named filename: String,
        fileManager: FileManager,
        rootDirectory: URL?
    ) throws -> URL {
        let root = rootDirectory ?? baseTemporaryDirectory(fileManager: fileManager)
        try fileManager.createDirectory(
            at: root,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        pruneStaleExports(in: root, fileManager: fileManager)

        let exportDir = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fileManager.createDirectory(
            at: exportDir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )

        let fileURL = exportDir.appendingPathComponent(filename, isDirectory: false)
        #if os(iOS)
        try payload.write(to: fileURL, options: [.atomic, .completeFileProtection])
        #else
        try payload.write(to: fileURL, options: .atomic)
        #endif
        try? fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        return fileURL
    }

    private static func resolvePayloadAndExtension(
        artifact: ArtifactPreview?,
        response: ArtifactContentResponse
    ) throws -> (Data, String) {
        switch response.kind {
        case .html:
            guard let html = response.content else {
                throw ArtifactExportError.unavailable("HTML artifact content is empty.")
            }
            return (Data(html.utf8), "html")

        case .markdown:
            guard let text = response.content else {
                throw ArtifactExportError.unavailable("Document content is empty.")
            }
            return (Data(text.utf8), "md")

        case .image:
            guard let dataUrl = response.dataUrl, let comma = dataUrl.firstIndex(of: ",") else {
                throw ArtifactExportError.invalidImageData
            }
            let header = String(dataUrl[..<comma]).lowercased()
            let base64 = String(dataUrl[dataUrl.index(after: comma)...])
            guard let imageData = Data(base64Encoded: base64, options: .ignoreUnknownCharacters), !imageData.isEmpty else {
                throw ArtifactExportError.invalidImageData
            }
            let ext: String
            if header.contains("image/jpeg") || header.contains("image/jpg") {
                ext = "jpg"
            } else if header.contains("image/webp") {
                ext = "webp"
            } else if header.contains("image/gif") {
                ext = "gif"
            } else if header.contains("image/svg+xml") {
                ext = "svg"
            } else if header.contains("image/png") {
                ext = "png"
            } else if let rel = artifact?.relativePath {
                let pathExt = (rel as NSString).pathExtension.lowercased()
                ext = ["png", "jpg", "jpeg", "webp", "gif", "svg"].contains(pathExt) ? pathExt : "png"
            } else {
                ext = "png"
            }
            return (imageData, ext)
        }
    }

    private static func pruneStaleExports(in root: URL, fileManager: FileManager) {
        guard let entries = try? fileManager.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        let cutoff = Date().addingTimeInterval(-staleRetentionSeconds)
        for url in entries {
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey])
            if let modified = values?.contentModificationDate, modified < cutoff {
                try? fileManager.removeItem(at: url)
            }
        }
    }
}
