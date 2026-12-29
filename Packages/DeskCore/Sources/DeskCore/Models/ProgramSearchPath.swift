import Foundation

/// Where to look for a program that the person starts from Terminal.
///
/// An app opened from Finder has a short search path without the folders that installers use, so the check asks
/// the person's own shell for its path and adds the usual folders in case the shell does not answer.
public enum ProgramSearchPath {
    static let marker = "DESK_PATH="

    /// Prints the shell's path on a line of its own, whatever a start-up file prints around it. `printenv` reads
    /// it from the environment, which gives the same form in every shell.
    public static let shellCommand = "/usr/bin/printf '\\n\(marker)'; /usr/bin/printenv PATH"

    /// The folders in the output of `shellCommand`. Relative ones are dropped: they mean nothing here.
    public static func folders(inShellOutput output: String) -> [String] {
        guard let line = output.split(whereSeparator: \.isNewline).last(where: { $0.hasPrefix(marker) }) else { return [] }
        return line.dropFirst(marker.count).split(separator: ":").map(String.init).filter { $0.hasPrefix("/") }
    }

    public static func usualFolders(home: String) -> [String] {
        ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "\(home)/.bun/bin", "\(home)/.cargo/bin", "\(home)/.npm-global/bin"]
    }

    public static func find(_ names: [String], in folders: [String], isExecutable: (String) -> Bool) -> Set<String> {
        Set(names.filter { name in folders.contains { isExecutable("\($0)/\(name)") } })
    }
}
