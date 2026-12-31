import UIKit

/// What VoiceOver would use. SwiftUI only builds its elements while something asks for them.
@MainActor
enum Accessibility {
    /// False when the simulator has no such switch.
    static func turnOn() -> Bool {
        let root = ProcessInfo.processInfo.environment["IPHONE_SIMULATOR_ROOT"] ?? ""
        guard let library = dlopen(root + "/usr/lib/libAccessibility.dylib", RTLD_NOW),
              let symbol = dlsym(library, "_AXSSetAutomationEnabled") else { return false }
        unsafeBitCast(symbol, to: (@convention(c) (UInt8) -> Void).self)(1)
        return true
    }

    /// Asked by selector: SwiftUI's elements need not declare the protocol.
    static func identifier(of object: NSObject) -> String? {
        let selector = NSSelectorFromString("accessibilityIdentifier")
        guard object.responds(to: selector) else { return nil }
        return object.perform(selector)?.takeUnretainedValue() as? String
    }

    /// `root` and everything below it, each once.
    static func elements(in root: NSObject) -> [NSObject] {
        var found: [NSObject] = [], seen: Set<ObjectIdentifier> = [], waiting = [root]
        while let object = waiting.popLast() {
            guard seen.insert(ObjectIdentifier(object)).inserted else { continue }
            found.append(object)
            waiting += (object.accessibilityElements ?? []).compactMap { $0 as? NSObject }
            let count = object.accessibilityElementCount()
            if count != NSNotFound, count > 0 { waiting += (0..<count).compactMap { object.accessibilityElement(at: $0) as? NSObject } }
            waiting += (object as? UIView)?.subviews ?? []
        }
        return found
    }
}
