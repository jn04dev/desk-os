import Foundation
import Testing
@testable import DeskCore

@Suite("DeskArtifactExporter")
struct DeskArtifactExporterTests {
    @Test("Sanitizes path traversal and preserves appropriate extensions for html, markdown, and image files")
    func sanitizesFilenamesAndResolvesExtensions() {
        #expect(
            DeskArtifactExporter.sanitizedFilename(
                relativePath: "../../secrets/report.html",
                title: "Report",
                defaultExtension: "html"
            ) == "report.html"
        )
        #expect(
            DeskArtifactExporter.sanitizedFilename(
                relativePath: "docs/Weekly Summary",
                title: "Weekly Summary",
                defaultExtension: "md"
            ) == "Weekly Summary.md"
        )
        #expect(
            DeskArtifactExporter.sanitizedFilename(
                relativePath: "notes/readme.txt",
                title: "Readme",
                defaultExtension: "md"
            ) == "readme.txt"
        )
        #expect(
            DeskArtifactExporter.sanitizedFilename(
                relativePath: "renders/hero.png",
                title: "Hero",
                defaultExtension: "jpg"
            ) == "hero.jpg"
        )
        #expect(
            DeskArtifactExporter.sanitizedFilename(
                relativePath: "..",
                title: "   ",
                defaultExtension: "html"
            ) == "Desk-Artifact.html"
        )
    }

    @Test("Exports HTML, Markdown, and base64 image data URLs to isolated temp files and cleans up cleanly")
    func exportsAllArtifactKindsAndCleansUp() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("desk-artifact-export-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        // 1) HTML export
        let htmlArtifact = ArtifactPreview(
            id: "a1",
            spaceKey: "webapp",
            kind: .html,
            title: "Launch Report",
            relativePath: "reports/launch-report.html",
            sizeBytes: 42,
            updatedAt: 1,
            local: false
        )
        let htmlResponse = ArtifactContentResponse(
            ok: true,
            id: "a1",
            kind: .html,
            title: "Launch Report",
            local: false,
            content: "<html><body><h1>Hello</h1></body></html>",
            dataUrl: nil,
            error: nil
        )
        let htmlURL = try DeskArtifactExporter.exportToTemporaryFile(
            artifact: htmlArtifact,
            response: htmlResponse,
            rootDirectory: tempRoot
        )
        #expect(htmlURL.lastPathComponent == "launch-report.html")
        #expect(try String(contentsOf: htmlURL, encoding: .utf8) == "<html><body><h1>Hello</h1></body></html>")

        // 2) Markdown export
        let mdResponse = ArtifactContentResponse(
            ok: true,
            id: "a2",
            kind: .markdown,
            title: "HANDOVER",
            local: false,
            content: "# Handover\nReady",
            dataUrl: nil,
            error: nil
        )
        let mdURL = try DeskArtifactExporter.exportToTemporaryFile(
            artifact: nil,
            response: mdResponse,
            rootDirectory: tempRoot
        )
        #expect(mdURL.lastPathComponent == "HANDOVER.md")
        #expect(try String(contentsOf: mdURL, encoding: .utf8) == "# Handover\nReady")

        // 3) Image export from base64 dataUrl
        let sampleBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let dataUrl = "data:image/png;base64,\(sampleBytes.base64EncodedString())"
        let imgArtifact = ArtifactPreview(
            id: "a3",
            spaceKey: "webapp",
            kind: .image,
            title: "Preview",
            relativePath: "renders/preview",
            sizeBytes: sampleBytes.count,
            updatedAt: 1,
            local: false
        )
        let imgResponse = ArtifactContentResponse(
            ok: true,
            id: "a3",
            kind: .image,
            title: "Preview",
            local: false,
            content: nil,
            dataUrl: dataUrl,
            error: nil
        )
        let imgURL = try DeskArtifactExporter.exportToTemporaryFile(
            artifact: imgArtifact,
            response: imgResponse,
            rootDirectory: tempRoot
        )
        #expect(imgURL.lastPathComponent == "preview.png")
        #expect(try Data(contentsOf: imgURL) == sampleBytes)

        // 4) Cleanup removes all exported files
        DeskArtifactExporter.cleanupAll(rootDirectory: tempRoot)
        #expect(!FileManager.default.fileExists(atPath: tempRoot.path))
    }

    @Test("Fails cleanly when response is unavailable or image data URL is malformed")
    func rejectsUnavailableOrMalformedArtifacts() {
        let badImg = ArtifactContentResponse(
            ok: true,
            id: "bad-img",
            kind: .image,
            title: "Broken",
            local: false,
            content: nil,
            dataUrl: "not-a-data-url",
            error: nil
        )
        #expect(throws: ArtifactExportError.invalidImageData) {
            _ = try DeskArtifactExporter.exportToTemporaryFile(artifact: nil, response: badImg)
        }

        let failedResp = ArtifactContentResponse(
            ok: false,
            id: "locked",
            kind: .markdown,
            title: "Locked",
            local: true,
            content: nil,
            dataUrl: nil,
            error: "Locked behind Face ID"
        )
        #expect(throws: ArtifactExportError.unavailable("Locked behind Face ID")) {
            _ = try DeskArtifactExporter.exportToTemporaryFile(artifact: nil, response: failedResp)
        }
    }
}
