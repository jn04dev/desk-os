import Foundation
import Testing
@testable import DeskCore

/// JND-229: the text size of the Spaces sidebar and of the Agenda, each on its own.
@Suite("Sidebar text size (JND-229)")
@MainActor
struct SidebarFontScaleTests {
    typealias Keys = DeskFeatureSettings.DefaultsKeys

    private static func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
        let suite = "desk.tests.sidebar-font-scale.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(defaults)
    }

    private static func store(_ defaults: UserDefaults) -> DeskStore {
        DeskStore(
            auth: DeskAuthManager(secretStore: InMemorySecretStore()), transport: MockHTTPTransport(),
            wsFactory: MockWebSocketFactory(), audioEngine: MockAudioDuplexEngine(), defaults: defaults
        )
    }

    // MARK: - The steps

    @Test("Standard gives back every size exactly, odd ones too", arguments: [0.3, 1, 2.5, 8.5, 9.75, 10.5, 11, 13.333, 26])
    func standardChangesNothing(base: CGFloat) {
        #expect(SidebarFontScale.standard.size(base) == base)
        #expect(SidebarFontScale.standard.spacing(base) == base)
        #expect(SidebarFontScale.standard.lines(2) == 2)
    }

    @Test("Each step is larger than the one before, in half points, and room grows slower than text")
    func stepsGrow() {
        #expect(SidebarFontScale.allCases.map(\.rawValue) == [1.0, 1.15, 1.30, 1.45])
        for base in stride(from: 8.0, through: 32, by: 0.5) {
            let sizes = SidebarFontScale.allCases.map { $0.size(base) }
            #expect(zip(sizes, sizes.dropFirst()).allSatisfy { $0 < $1 }, "\(base): \(sizes)")
            for scale in SidebarFontScale.allCases.dropFirst() {
                #expect((scale.size(base) * 2).truncatingRemainder(dividingBy: 1) == 0)
                #expect((scale.spacing(base) * 2).truncatingRemainder(dividingBy: 1) == 0)
                #expect(abs(scale.size(base) - base * scale.rawValue) <= 0.2501)
                #expect(scale.spacing(base) >= base && scale.spacing(base) <= scale.size(base))
            }
        }
        #expect(SidebarFontScale.allCases.map { $0.lines(2) } == [2, 3, 3, 3])
    }

    @Test("A value that is no step becomes the nearest one", arguments: [
        (-4.0, SidebarFontScale.standard), (0, .standard), (1.05, .standard), (1.1, .medium), (1.29, .large),
        (1.44, .extraLarge), (99, .extraLarge), (.nan, .standard), (.infinity, .standard),
    ])
    func nearest(value: Double, scale: SidebarFontScale) {
        #expect(SidebarFontScale(nearest: value) == scale)
    }

    // MARK: - Keeping the choice

    @Test("Nothing saved is the standard size in both, so an update changes nothing")
    func defaultIsStandard() throws {
        try Self.withDefaults { defaults in
            let settings = DeskFeatureSettings.load(from: defaults)
            #expect(settings.spacesSidebarFontScale == .standard && settings.agendaSidebarFontScale == .standard)
            #expect(DeskFeatureSettings() == settings)
            let store = Self.store(defaults)
            #expect(store.spacesSidebarFontScale == .standard && store.agendaSidebarFontScale == .standard)
        }
        let old = try JSONDecoder().decode(DeskFeatureSettings.self, from: Data(#"{"showTurnReceipts":false}"#.utf8))
        #expect(old.spacesSidebarFontScale == .standard && old.agendaSidebarFontScale == .standard)
    }

    @Test("Each sidebar keeps its own size across launches")
    func independentAndKept() throws {
        try Self.withDefaults { defaults in
            let store = Self.store(defaults)
            store.setAgendaSidebarFontScale(.large)
            #expect(store.spacesSidebarFontScale == .standard)
            #expect(defaults.object(forKey: Keys.spacesSidebarFontScale) == nil)
            #expect(defaults.double(forKey: Keys.agendaSidebarFontScale) == 1.30)

            store.setSpacesSidebarFontScale(.medium)
            let next = Self.store(defaults)
            #expect(next.spacesSidebarFontScale == .medium && next.agendaSidebarFontScale == .large)

            next.setAgendaSidebarFontScale(.standard)
            let last = Self.store(defaults)
            #expect(last.spacesSidebarFontScale == .medium && last.agendaSidebarFontScale == .standard)
        }
    }

    @Test("A damaged or foreign saved value never gives a size that is not offered")
    func savedValuesAreBounded() throws {
        try Self.withDefaults { defaults in
            defaults.set(12.0, forKey: Keys.spacesSidebarFontScale)
            defaults.set("large", forKey: Keys.agendaSidebarFontScale)
            let settings = DeskFeatureSettings.load(from: defaults)
            #expect(settings.spacesSidebarFontScale == .extraLarge && settings.agendaSidebarFontScale == .standard)
        }
    }

    @Test("Saving and encoding the settings keep both sizes")
    func roundTrips() throws {
        let settings = DeskFeatureSettings(spacesSidebarFontScale: .extraLarge, agendaSidebarFontScale: .medium)
        try Self.withDefaults { defaults in
            settings.save(to: defaults)
            #expect(DeskFeatureSettings.load(from: defaults) == settings)
        }
        #expect(try JSONDecoder().decode(DeskFeatureSettings.self, from: JSONEncoder().encode(settings)) == settings)
        let foreign = try JSONDecoder().decode(DeskFeatureSettings.self, from: Data(#"{"agendaSidebarFontScale":7}"#.utf8))
        #expect(foreign.agendaSidebarFontScale == .extraLarge)
    }

    // MARK: - Wiring

    /// Sheets take the environment of the view they open from, so the size is set inside each sidebar, before its sheets.
    @Test("The Agenda sets its size around its own content, so its sheets keep the standard one", arguments: [
        ("MacAgendaRail", "DeskMacApp/Views/MacAgendaRail.swift"), ("AgendaSheetView", "DeskApp/Views/AgendaSheetView.swift"),
    ])
    func sheetsStayStandard(name: String, path: String) throws {
        let view = try MacSourceGuard.structSource(named: name, in: path)
        let scale = try #require(view.range(of: ".environment(\\.sidebarFontScale, scale)"))
        let sheet = try #require(view.range(of: ".sheet("))
        #expect(scale.upperBound < sheet.lowerBound)
    }

    @Test("Both settings are in the Appearance section of both apps", arguments: [
        "DeskMacApp/Views/MacSettingsSheet.swift", "DeskApp/Views/SettingsSheet.swift",
    ])
    func settingsOfferBoth(path: String) throws {
        let sheet = try MacSourceGuard.strippedSource(path)
        let start = try #require(sheet.range(of: "Section(\"Appearance\")"))
        let rest = sheet[start.upperBound...]
        let end = rest.range(of: "Section")?.lowerBound ?? rest.endIndex
        #expect(rest[..<end].contains("SidebarFontScalePickers(store: store)"))
    }
}
