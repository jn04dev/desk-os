import DeskCore
import SwiftUI

// MARK: - Point At (JND-146)

extension Image {
    /// The whole image, as large as fits, with the tool exactly over it.
    func pointable(with tool: PointAtTool) -> some View {
        resizable()
            .scaledToFit()
            .overlay { PointAtOverlay(tool: tool) }
    }
}

/// Lies exactly over the image. Takes the drag that draws the box, and shows the box.
struct PointAtOverlay: View {
    @Bindable var tool: PointAtTool
    @Environment(\.deskPalette) private var palette

    var body: some View {
        if tool.isOn {
            GeometryReader { geo in
                ZStack(alignment: .topLeading) {
                    if let box = tool.box?.rect(in: geo.size) {
                        // Everything but the box is dimmed.
                        Path { path in
                            path.addRect(CGRect(origin: .zero, size: geo.size))
                            path.addRect(box)
                        }
                        .fill(Color.black.opacity(0.45), style: FillStyle(eoFill: true))
                        Rectangle()
                            .stroke(palette.accent, lineWidth: 2)
                            .frame(width: box.width, height: box.height)
                            .offset(x: box.minX, y: box.minY)
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .local).onChanged { drag in
                        tool.box = PointAtBox(from: drag.startLocation, to: drag.location, in: geo.size)
                    }
                )
            }
            .accessibilityElement()
            .accessibilityLabel("Image area for Point At. Drag to draw a box.")
        }
    }
}

/// The row under the image: the button that starts the tool, then the note and what to do with it.
struct PointAtBar: View {
    @Bindable var tool: PointAtTool
    let onAdd: () -> Void

    @FocusState private var isNoteFocused: Bool
    @Environment(\.deskPalette) private var palette

    var body: some View {
        HStack(spacing: 10) {
            if !tool.isOn {
                Spacer()
                Button {
                    tool.start()
                } label: {
                    Label("Point At", systemImage: "viewfinder")
                }
                .foregroundStyle(palette.accent)
            } else {
                if tool.box == nil {
                    Text("Drag a box around the part you mean")
                        .foregroundStyle(palette.inkSecondary)
                    Spacer()
                } else {
                    TextField("Short note about this part", text: $tool.note)
                        .textFieldStyle(.plain)
                        .foregroundStyle(palette.inkPrimary)
                        .focused($isNoteFocused)
                        .onSubmit(onAdd)
                }
                Button("Cancel") { tool.stop() }
                    .foregroundStyle(palette.inkSecondary)
                if tool.box != nil {
                    Button("Add to Message", action: onAdd)
                        .fontWeight(.semibold)
                        .foregroundStyle(palette.accent)
                }
            }
        }
        .buttonStyle(.plain)
        .font(.system(size: SharedMetrics.body))
        .frame(minHeight: SharedMetrics.touchHeight)
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(palette.surface.opacity(0.6))
    }
}
