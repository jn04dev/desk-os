import Foundation
import Testing
@testable import DeskCore

@Suite("The progress pill in the iPhone header (JND-170)")
@MainActor
struct SpaceProgressTrackerTests {
    typealias F = DeskChromeStateTests

    /// A tracker on a clock that the test moves. `alpha` is on screen.
    @MainActor
    private final class Bench {
        var time = Date(timeIntervalSince1970: 1_000)
        var spaces: [Space] = []
        var viewedKey = "alpha"
        lazy var tracker = SpaceProgressTracker(now: { [unowned self] in self.time })

        func see(alpha: PaneStatus = .idle, web: PaneStatus = .idle, webIsPrivate: Bool = false, after seconds: TimeInterval = 0) {
            spaces = [
                F.space("alpha", number: 1, status: alpha, feed: []),
                F.space("web", number: 2, status: web, feed: [], local: webIsPrivate),
            ]
            pass(seconds)
            tracker.observe(spaces: spaces, viewedKey: viewedKey)
        }

        func pass(_ seconds: TimeInterval) {
            time.addTimeInterval(seconds)
            tracker.refresh()
        }

        func handle(_ event: SpaceProgressTracker.VoiceEvent) { tracker.handle(event, spaces: spaces) }
        func finished(_ key: String) -> SpaceProgressTracker.VoiceEvent {
            .finished(AgentCompletion(id: "done-1", spaceKey: key, label: key.uppercased()))
        }

        var title: String? { tracker.pill?.title }
    }

    @Test("The Space on screen goes from working to done, and the pill leaves by itself")
    func viewedSpace() {
        let b = Bench()
        b.see()
        #expect(b.title == nil)
        b.see(alpha: .working)
        #expect(b.title == "Working...")
        #expect(b.tracker.pill?.isElsewhere == false)
        b.see(after: 60)
        #expect(b.title == "Working...", "an agent pauses for a moment between two steps")
        b.see(alpha: .working, after: 1)
        b.see(after: 1)
        b.pass(2)
        #expect(b.title == "Done")
        b.pass(6)
        #expect(b.title == nil)
        b.see(after: 5)
        #expect(b.title == nil)
    }

    @Test("A turn that waits for the owner is neither working nor done")
    func blocked() {
        let b = Bench()
        b.see(alpha: .working)
        b.see(alpha: .waiting, after: 1)
        b.pass(60)
        #expect(b.title == nil)
        b.see(alpha: .working)
        b.see(alpha: .stopped)
        b.pass(60)
        #expect(b.title == nil, "a stopped agent finished nothing")
    }

    @Test("Another Space on screen starts without the news of the last one")
    func switchingSpaces() {
        let b = Bench()
        b.see(alpha: .working)
        b.viewedKey = "web"
        b.see(alpha: .working)
        #expect(b.title == nil)
    }

    @Test("Work handed to another Space is named, also before a snapshot shows it, until it is opened")
    func dispatchedWork() {
        let b = Bench()
        b.see(alpha: .working)
        b.handle(.dispatched(label: "WEB"))
        #expect(b.title == "WEB: Working...")
        #expect(b.tracker.pill?.isElsewhere == true)
        b.see(web: .working, after: 5)
        b.see(after: 60)
        b.pass(2)
        #expect(b.title == "WEB: Done")
        b.pass(60)
        #expect(b.title == "WEB: Done")
        b.viewedKey = "web"
        b.see()
        #expect(b.title == nil)
    }

    @Test("Opening the Space of a running task keeps its pill")
    func openingARunningTask() {
        let b = Bench()
        b.see()
        b.handle(.dispatched(label: "WEB"))
        b.see(web: .working)
        b.viewedKey = "web"
        b.see(web: .working)
        #expect(b.title == "Working...")
        #expect(b.tracker.pill?.spaceKey == "web")
    }

    @Test("A completion event tells of a turn too short for any snapshot")
    func shortTurn() {
        let b = Bench()
        b.see()
        b.handle(.dispatched(label: "WEB"))
        b.handle(b.finished("web"))
        #expect(b.title == "WEB: Done")
        b.pass(300)
        #expect(b.title == nil)

        b.handle(b.finished("alpha"))
        #expect(b.title == "Done")
        b.see(alpha: .working)
        b.handle(b.finished("alpha"))
        #expect(b.title == "Working...", "some other pane finished: the lead agent still works")
    }

    @Test("The timer never waits for a moment that has passed, whatever the agents do")
    func timerDoesNotSpin() {
        let b = Bench()
        b.see()
        b.handle(.dispatched(label: "WEB"))
        b.see(web: .working)
        b.see(after: 40)
        b.pass(2)
        #expect(b.title == "WEB: Done")
        b.see(web: .stopped, after: 1)
        #expect(b.title == "WEB: Done")
        #expect(b.tracker.nextChange.map { $0 > b.time } == true)

        for alpha in [PaneStatus.working, .idle, .waiting, .stopped, .done] {
            for web in [PaneStatus.idle, .stopped, .working, .waiting, .done, .idle] {
                b.handle(.dispatched(label: "WEB"))
                b.see(alpha: alpha, web: web, after: 7)
                #expect(b.tracker.nextChange.map { $0 > b.time } != false, "\(alpha) \(web)")
                b.pass(31)
                #expect(b.tracker.nextChange.map { $0 > b.time } != false, "\(alpha) \(web)")
            }
        }
    }

    @Test("A task that never shows as started is dropped")
    func neverStarted() {
        let b = Bench()
        b.see()
        b.handle(.dispatched(label: "WEB"))
        b.pass(29)
        #expect(b.title == "WEB: Working...")
        b.pass(1)
        #expect(b.title == nil)
    }

    @Test("A Space that turns private, closes or cannot be told apart has no pill")
    func privateOrUnknown() {
        let b = Bench()
        b.see()
        b.handle(.dispatched(label: "NOWHERE"))
        #expect(b.title == nil)
        b.handle(.dispatched(label: "WEB"))
        b.see(web: .working)
        b.see(web: .working, webIsPrivate: true)
        #expect(b.title == nil)
        b.handle(.dispatched(label: "WEB"))
        #expect(b.title == nil)

        b.see()
        b.handle(.dispatched(label: "WEB"))
        b.tracker.observe(spaces: [], viewedKey: nil)
        #expect(b.title == nil)
    }

    @Test("The store feeds it from snapshots and from the choice of Space")
    func storeFeedsIt() {
        let store = F.viewingAlpha()
        #expect(store.progress.pill?.title == "Working...")
        #expect(store.progress.pill?.spaceKey == "alpha")
        store.selectedSpaceKey = "athena"
        #expect(store.progress.pill == nil)
        store.selectedSpaceKey = "beta"
        #expect(store.progress.pill?.spaceKey == "beta")
        store.voice.workHandler?(.dispatched(label: "GAMMA"))
        #expect(store.progress.pill?.title == "GAMMA: Working...")
    }

    @Test("The speaking rate is kept, and shown only while the server offers it")
    func speakingRate() throws {
        let defaults = UserDefaults(suiteName: "SpaceProgressTrackerTests-\(UUID().uuidString)")!
        let store = DeskStore(audioEngine: MockAudioDuplexEngine(), defaults: defaults)
        store.setGeminiSpeakingRate("brisk")
        #expect(store.geminiSpeakingRate == nil)
        let again = DeskStore(audioEngine: MockAudioDuplexEngine(), defaults: defaults)
        #expect(again.voice.preferredSpeakingRate == "brisk")

        let status = try JSONDecoder().decode(VoiceEngineStatus.self, from: Data(
            #"{"engine":"gemini_live","label":"Gemini Live","ready":true,"isCloud":true,"audioOut":"pcm16","hint":"","speakingRate":"normal","speakingRates":["normal","brisk"]}"#.utf8
        ))
        #expect(status.speakingRate == "normal")
        #expect(status.speakingRates == ["normal", "brisk"])
    }
}
