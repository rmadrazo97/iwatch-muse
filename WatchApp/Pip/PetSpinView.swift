import SwiftUI
import UIKit

/// Turn the Digital Crown (or drag sideways) to spin the pet around.
///
/// The frames are the pack's turntable: front, then turning right, round to
/// the back and on to the front again (36 rendered views for a 3D pet, 6 for
/// one cut from concept art). Only shown when the chosen pet's pack has a
/// turntable; frames are decoded as the crown reaches them.
///
/// watchOS8: `focusable()` and `digitalCrownRotation(_:from:through:by:sensitivity:isContinuous:isHapticFeedbackEnabled:)`
/// are watchOS 6/7 APIs.
struct PetSpinView: View {
    let name: String
    let frames: FrameAnimation
    @State private var crown: Double
    @State private var dragStart: Double?

    init(name: String, frames: FrameAnimation, startFrame: Int = 0) {
        self.name = name
        self.frames = frames
        _crown = State(initialValue: Double(startFrame))
    }

    private var pointsPerView: Double { max(4, 150 / Double(max(1, frames.count))) }

    private var index: Int {
        let count = max(1, frames.count)
        return ((Int(crown.rounded()) % count) + count) % count
    }

    var body: some View {
        VStack(spacing: 4) {
            if let image = frames.image(index) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
            } else {
                Text("No pictures yet").foregroundColor(.secondary)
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
                    // About 150 points of drag (a screen width) per full turn; dragging right turns the face right.
                    crown = start + Double(drag.translation.width) / pointsPerView
                }
                .onEnded { _ in
                    dragStart = nil
                    crown = Double(index)  // back inside the crown's range
                }
        )
        .navigationTitle(name)
    }
}
