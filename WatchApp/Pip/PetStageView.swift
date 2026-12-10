import SwiftUI

/// The home screen's pet: the character renderer plus the touch gestures and
/// small reactions (a bounce on a poke, dozing when idle).
///
/// This is the only place the home screen uses `LiveCharacterView`. The
/// renderer and the pet packs stay untouched; reactions are effects around it,
/// not new character states.
struct PetStageView: View {
    let state: CharacterState
    let palette: Palette
    let animations: [CharacterState: FrameAnimation]
    @ObservedObject var mouth: MouthClock
    var charging = false
    var isSleepy = false
    /// Changes on every poke or shake; each change bounces the pet once.
    var pokes = 0

    var onTap: () -> Void = {}
    var onDoubleTap: () -> Void = {}
    var onLongPress: () -> Void = {}

    @State private var bounce = false

    var body: some View {
        LiveCharacterView(state: state, palette: palette, animations: animations, mouth: mouth, charging: charging)
            .scaleEffect(x: bounce ? 1.08 : 1, y: bounce ? 0.9 : 1, anchor: .bottom)
            .opacity(isSleepy ? 0.7 : 1)
            .overlay(sleepMarks, alignment: .topTrailing)
            .contentShape(Rectangle())
            // watchOS8: a double tap declared before the single tap wins; the single
            // tap fires once the double tap has failed.
            .onTapGesture(count: 2, perform: onDoubleTap)
            .onTapGesture(perform: onTap)
            .onLongPressGesture(minimumDuration: 0.5, perform: onLongPress)
            .onChange(of: pokes) { _ in
                withAnimation(.spring(response: 0.18, dampingFraction: 0.5)) { bounce = true }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.45)) { bounce = false }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Your pet")
            .accessibilityHint("Tap to poke, double-tap to talk, hold for the menu")
    }

    @ViewBuilder
    private var sleepMarks: some View {
        if isSleepy {
            VStack(alignment: .trailing, spacing: 0) {
                Text("z").font(.headline)
                Text("z").font(.footnote).padding(.trailing, 8)
            }
            .foregroundColor(.secondary)
            .padding(.top, 4)
        }
    }
}

/// A still, idle portrait of the pet for the My pet screen.
struct PetPortraitView: View {
    let palette: Palette
    let animations: [CharacterState: FrameAnimation]

    var body: some View {
        LiveCharacterView(state: .idle, palette: palette, animations: animations, mouth: MouthClock())
    }
}
