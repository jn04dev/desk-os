import DeskCore
import WidgetKit

/// Hands what needs the person to the widget (JND-146). Does nothing in a copy of the app that was signed
/// without the shared folder.
@MainActor
final class WidgetGlanceWriter {
    private let file = DeskGlanceFile()

    func show(_ glance: DeskGlance?) {
        guard let file else { return }
        file.write(glance)
        WidgetCenter.shared.reloadTimelines(ofKind: DeskGlanceFile.widgetKind)
    }
}
