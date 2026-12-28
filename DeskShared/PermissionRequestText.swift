import DeskCore
import SwiftUI

/// What an agent asks permission for, letter for letter: the words next to Allow and Deny are the words
/// that get approved. Never Markdown, because a table drops its pipes and a link hides its address.
struct PermissionRequestText: View {
    let prompt: PermissionPrompt

    var body: some View {
        Text(verbatim: prompt.promptText)
    }
}
