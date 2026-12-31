import DeskCore
import Foundation

/// Asks the agent programs on this Mac whether they are signed in, with their own command for that. It opens none
/// of their files, and what they answer goes no further than `AgentCLI.signIn(exitCode:output:)`.
struct MacAgentSignInProbe: AgentSignInProbing {
    private static let timeout: TimeInterval = 12

    func signIn(of agent: AgentCLI) async -> AgentSignIn {
        guard let found = await MacSetupProbe.locate(agent.executableName) else { return .notInstalled }
        // Some of them are scripts, which look for the program that runs them in PATH.
        let path = (found.folders + ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]).joined(separator: ":")
        let answer = await MacCommandRunner.run(found.file, agent.statusArguments, path: path, withErrors: true, timeout: Self.timeout)
        return agent.signIn(exitCode: answer.exitCode, output: answer.output)
    }
}
