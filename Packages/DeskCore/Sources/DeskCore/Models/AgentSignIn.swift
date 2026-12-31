import Foundation

/// Whether an agent program is there and signed in.
public enum AgentSignIn: Sendable, Equatable {
    case notInstalled, signedIn, signedOut
    /// The program is there but gave no clear answer, for example because it is an old version.
    case unknown
}

public extension AgentCLI {
    /// The program's own question "am I signed in?" (checked 2026-12-31). Desk asks the program, so it never opens a
    /// file with a key or a password in it.
    var statusArguments: [String] {
        switch self {
        case .claude: ["auth", "status"]
        case .codex: ["login", "status"]
        case .antigravity: ["login", "--status"]
        }
    }

    var signInCommand: String {
        switch self {
        case .claude: "claude auth login"
        case .codex: "codex login"
        case .antigravity: "agy login"
        }
    }

    var maker: String {
        switch self {
        case .claude: "Anthropic"
        case .codex: "OpenAI"
        case .antigravity: "Google"
        }
    }

    /// Reads the answer. It may name an account, so only the yes or no leaves this function.
    /// - Parameter exitCode: nil when the program did not end in time.
    func signIn(exitCode: Int32?, output: String) -> AgentSignIn {
        guard let exitCode else { return .unknown }
        switch self {
        case .claude:
            struct Answer: Decodable { let loggedIn: Bool }
            // A line before the answer, such as a notice of an update, is passed over.
            guard let start = output.firstIndex(of: "{"), let end = output.lastIndex(of: "}"), start < end,
                  let answer = try? JSONDecoder().decode(Answer.self, from: Data(output[start...end].utf8))
            else { return .unknown }
            return answer.loggedIn ? .signedIn : .signedOut
        case .codex:
            if output.localizedCaseInsensitiveContains("not logged in") { return .signedOut }
            return exitCode == 0 && output.localizedCaseInsensitiveContains("logged in") ? .signedIn : .unknown
        case .antigravity:
            // An older version does not know the question and prints how to use it.
            if output.localizedCaseInsensitiveContains("usage") || output.localizedCaseInsensitiveContains("unknown") { return .unknown }
            switch exitCode {
            case 0: return .signedIn
            case 1: return .signedOut
            default: return .unknown
            }
        }
    }
}
