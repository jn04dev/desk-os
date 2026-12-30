import CryptoKit
import DeskCore
import Foundation
import Security

/// Reads who signed a program, from macOS itself and without Apple's command line tools (JND-207).
enum MacCodeSignature {
    enum SignatureError: Error, LocalizedError {
        case notValid(String, OSStatus)

        var errorDescription: String? {
            switch self {
            case .notValid(let name, let status): return "The code signature of \(name) is not valid (\(status))."
            }
        }
    }

    /// Throws when the signature is not valid, or names a team that Apple's certificates do not confirm.
    static func signer(of url: URL) throws -> CodeSigner {
        func check(_ status: OSStatus) throws {
            if status != errSecSuccess { throw SignatureError.notValid(url.lastPathComponent, status) }
        }
        var found: SecStaticCode?
        try check(SecStaticCodeCreateWithPath(url as CFURL, [], &found))
        guard let code = found else { throw SignatureError.notValid(url.lastPathComponent, errSecCSInternalError) }
        let strict = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate)
        try check(SecStaticCodeCheckValidity(code, strict, nil))

        var details: CFDictionary?
        try check(SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &details))
        let info = details as? [String: Any] ?? [:]
        if let team = info[kSecCodeInfoTeamIdentifier as String] as? String {
            // The team is only a word in the signature until the certificates behind it are Apple's. Anybody can
            // write that word, so one that is more than letters and digits must not get into the question.
            guard !team.isEmpty, team.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) }) else {
                throw SignatureError.notValid(url.lastPathComponent, errSecCSSignatureInvalid)
            }
            var requirement: SecRequirement?
            let text = "anchor apple generic and certificate leaf[subject.OU] = \"\(team)\""
            try check(SecRequirementCreateWithString(text as CFString, [], &requirement))
            try check(SecStaticCodeCheckValidity(code, strict, requirement))
            return .team(team)
        }
        guard let leaf = (info[kSecCodeInfoCertificates as String] as? [SecCertificate])?.first else { return .adHoc }
        let sum = SHA256.hash(data: SecCertificateCopyData(leaf) as Data)
        return .certificate(sum.map { String(format: "%02x", $0) }.joined())
    }
}
