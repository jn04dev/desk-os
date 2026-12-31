import Foundation

/// The words around the guided tour (JND-220), written by Claude Fable 5.2 High (JND-178). Change them there, not here.
public enum TourCopy {
    public static let helpButton = "Guided tour"
    public static let skipStep = "Skip this step"
    public static let endTour = "End tour"
    public static let next = "Next"
    public static let back = "Back"
    public static let done = "Done"
    public static let startOver = "Start over"
    public static let moreTips = "More tips"
    public static let fewerTips = "Fewer tips"
    public static let showIt = "Show it"
    public static let hiddenNote = "This part of Desk is hidden right now. Show it to go on, or skip this step."
    public static let settingsTour = "Take the guided tour"
    public static let settingsTourNote = "Starts the tour at the first step. The ? button in the top bar goes on where you stopped."
    public static let runSetup = "Run Setup & Tour"
    public static let runSetupNote = "Opens the setup window again: the check of this Mac, your agents, then the guided tour."
    public static let menuItem = "Run Setup & Tour..."

    public static func progress(_ step: Int, of total: Int) -> String {
        "Step \(step) of \(total)"
    }
}
