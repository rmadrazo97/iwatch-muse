import SwiftUI
import UIKit

/// Turn the Digital Crown (or drag sideways) to spin the pet around.
///
/// The frames are the pack's turntable: front, then turning right, round to
/// the back and on to the front again (the far side is the mirrored near side).
/// Only shown when the chosen pet's pack has a turntable.
///
/// watchOS8: `focusable()` and `digitalCrownRotation(_:from:through:by:sensitivity:isContinuous:isHapticFeedbackEnabled:)`
/// are watchOS 6/7 APIs.
struct PetSpinView: View {
    let name: String
    let frames: [UIImage]
    @State private var crown: Double
    @State private var dragStart: Double?

    init(name: String, frames: [UIImage], startFrame: Int = 0) {
        self.name = name
        self.frames = frames
        _crown = State(initialValue: Double(startFrame))
    }

    private var index: Int {
        let count = max(1, frames.count)
        return ((Int(crown.rounded()) % count) + count) % count
    }

    var body: some View {
        VStack(spacing: 4) {
            if frames.isEmpty {
                Text("No pictures yet").foregroundColor(.secondary)
            } else {
                Image(uiImage: frames[index])
                    .resizable()
                    .scaledToFit()
            }
            Text("Turn the crown to spin \(name)")
                .font(.footnote)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
        }
        .contentShape(Rectangle())
        .focusable()
        // Continuous, one detent (and haptic tick) per view.
        .digitalCrownRotation($crown, from: 0, through: Double(max(1, frames.count)), by: 1,
                              sensitivity: .medium, isContinuous: true, isHapticFeedbackEnabled: true)
        .gesture(
            DragGesture(minimumDistance: 4)
                .onChanged { drag in
                    let start = dragStart ?? crown
                    dragStart = start
                    // About 24 points of drag per view; dragging right turns the face right.
                    crown = start + Double(drag.translation.width) / 24
                }
                .onEnded { _ in
                    dragStart = nil
                    crown = Double(index)  // back inside the crown's range
                }
        )
        .navigationTitle(name)
    }
}
