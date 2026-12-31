import Darwin
import DeskCore
import Foundation

/// Looks for programs on this Mac for the setup check. It starts none of them.
struct MacSetupProbe: MacSetupProbing {
    /// A start-up file that waits for something must not hold up the check.
    private static let shellTimeout: TimeInterval = 5

    func installedPrograms(_ names: [String]) async -> Set<String> {
        let usual = ProgramSearchPath.usualFolders(home: NSHomeDirectory())
        var found = Self.find(names, in: usual)
        // Starting the person's shell runs their start-up files, so it is only for what is still missing.
        if found.count < names.count {
            found.formUnion(Self.find(names, in: await Self.shellFolders()))
        }
        return found
    }

    func hasServerFolder() async -> Bool {
        FileManager.default.fileExists(atPath: NSHomeDirectory() + "/.desk-v2")
    }

    private static func find(_ names: [String], in folders: [String]) -> Set<String> {
        ProgramSearchPath.find(names, in: folders) { path in
            var isFolder: ObjCBool = false
            return FileManager.default.fileExists(atPath: path, isDirectory: &isFolder)
                && !isFolder.boolValue
                && FileManager.default.isExecutableFile(atPath: path)
        }
    }

    /// The folders of the person's own shell. Its start-up files may print anything, so the answer is marked.
    private static func shellFolders() async -> [String] {
        guard let shell = getpwuid(getuid()).flatMap({ String(validatingCString: $0.pointee.pw_shell) }),
              FileManager.default.isExecutableFile(atPath: shell)
        else { return [] }
        let answer = await MacCommandRunner.run(
            shell, ["-l", "-i", "-c", ProgramSearchPath.shellCommand], timeout: shellTimeout
        )
        return ProgramSearchPath.folders(inShellOutput: answer.output)
    }

    /// The file of one program, and all folders programs are looked for in.
    static func locate(_ name: String) async -> (file: String, folders: [String])? {
        let usual = ProgramSearchPath.usualFolders(home: NSHomeDirectory())
        if let file = file(name, in: usual) { return (file, usual) }
        let folders = await shellFolders()
        return file(name, in: folders).map { ($0, folders + usual) }
    }

    private static func file(_ name: String, in folders: [String]) -> String? {
        folders.first { !find([name], in: [$0]).isEmpty }.map { $0 + "/" + name }
    }
}
