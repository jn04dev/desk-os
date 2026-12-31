import SwiftUI

/// Harness stand-in for the app's `MacRichMarkdownView` (`DeskMacApp/Views/MacFeedView.swift`), which the file
/// preview pane shows Markdown files with: finished text only, as in the pane.
struct MacRichMarkdownView: View {
    let text: String

    var body: some View {
        MacFinishedMarkdownView(text: text, isLocal: false, onReferenceCodeTapped: nil)
    }
}
