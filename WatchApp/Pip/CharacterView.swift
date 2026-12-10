import SwiftUI

// The character is an original design for iwatch-muse: a soft, wobbly jelly
// blob with a round face, drawn only with SwiftUI shapes. It is the placeholder
// for every pet (in that pet's colours) until the pet's art pack has frames,
// and the offline fallback after that.
// Everything it draws is a pure function of (state, palette, time), so the same
// view renders live animation and frozen frames for screenshots.

struct Palette {
    let top: Color
    let bottom: Color
    let cheek: Color
    let ink: Color
    let glow: Color

    /// Colours from a pet manifest.
    init(colors: PetColors) {
        self.init(top: Color(hex: colors.top), bottom: Color(hex: colors.bottom), cheek: Color(hex: colors.cheek),
                  ink: Color(hex: colors.ink), glow: Color(hex: colors.glow))
    }

    init(top: Color, bottom: Color, cheek: Color, ink: Color, glow: Color) {
        self.top = top
        self.bottom = bottom
        self.cheek = cheek
        self.ink = ink
        self.glow = glow
    }

    /// Washed-out colours for the error look.
    var muted: Palette {
        Palette(top: Color(white: 0.78), bottom: Color(white: 0.50),
                cheek: Color(red: 0.70, green: 0.62, blue: 0.70), ink: ink, glow: Color(white: 0.7))
    }
}

/// A circle whose radius wobbles gently, like a jelly.
struct BlobShape: Shape {
    var phase: Double
    var wobble: Double

    var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(phase, wobble) }
        set { phase = newValue.first; wobble = newValue.second }
    }

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let rx = Double(rect.width) / 2
        let ry = Double(rect.height) / 2
        let steps = 48
        var path = Path()
        for i in 0...steps {
            let theta = Double(i) / Double(steps) * 2 * .pi
            let r = 1
                + wobble * sin(3 * theta + phase)
                + wobble * 0.6 * sin(5 * theta - phase * 0.7)
            // Slightly flatter bottom so it "sits".
            let squat = sin(theta) > 0 ? 1 - 0.06 * sin(theta) : 1
            let point = CGPoint(x: Double(center.x) + rx * r * cos(theta),
                                y: Double(center.y) + ry * r * squat * sin(theta))
            if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        path.closeSubpath()
        return path
    }
}

/// A simple arc used for smiles, frowns and closed eyes.
struct ArcShape: Shape {
    /// Positive curves down at the ends (smile), negative curves up (frown).
    var curve: Double

    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.midY))
        p.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.midY),
                       control: CGPoint(x: rect.midX, y: Double(rect.midY) + curve * Double(rect.height)))
        return p
    }
}

struct CharacterView: View {
    let state: CharacterState
    let basePalette: Palette
    /// Seconds since some reference; drives all motion.
    let time: Double
    /// Seconds since the speech synthesizer started the current word.
    let sinceWord: Double
    var charging: Bool = false

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            ZStack {
                background(side: side)
                blob(side: side)
                    .frame(width: side * 0.78, height: side * 0.72)
                    .scaleEffect(x: breathe.x, y: breathe.y, anchor: .bottom)
                    .rotationEffect(.degrees(tilt))
                    .offset(x: shakeX(side: side), y: bounceY(side: side))
                foreground(side: side)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .accessibilityElement()
        .accessibilityLabel(Text(accessibilityText))
    }

    private var palette: Palette {
        state == .error ? basePalette.muted : basePalette
    }

    // MARK: Motion

    private var breathe: (x: Double, y: Double) {
        switch state {
        case .idle:
            let s = sin(time * 1.6) * 0.03
            return (1 - s * 0.5, 1 + s)
        case .listening:
            let s = sin(time * 4.0) * 0.035
            return (1.02 - s * 0.5, 1.04 + s)
        case .thinking:
            let s = sin(time * 1.1) * 0.02
            return (1 + s, 1 - s)
        case .speaking:
            let s = abs(sin(time * 7.0)) * 0.035
            return (1 + s * 0.4, 1 - s * 0.3 + 0.02)
        case .error:
            return (1.03, 0.95)
        }
    }

    private var tilt: Double {
        switch state {
        case .idle: return sin(time * 0.7) * 2.5
        case .listening: return sin(time * 1.5) * 1.5
        case .thinking: return 7 + sin(time * 0.9) * 2
        case .speaking: return sin(time * 2.2) * 3
        case .error: return -4
        }
    }

    private func bounceY(side: CGFloat) -> CGFloat {
        switch state {
        case .speaking: return -CGFloat(abs(sin(time * 7.0))) * side * 0.02
        case .listening: return -side * 0.02
        default: return 0
        }
    }

    private func shakeX(side: CGFloat) -> CGFloat {
        guard state == .error else { return 0 }
        // A short shiver every 2 seconds.
        let local = time.truncatingRemainder(dividingBy: 2.0)
        guard local < 0.4 else { return 0 }
        return CGFloat(sin(local * 60) * (0.4 - local) * 0.08) * side
    }

    private var wobble: Double {
        switch state {
        case .idle: return 0.025
        case .listening: return 0.035
        case .thinking: return 0.02
        case .speaking: return 0.04
        case .error: return 0.012
        }
    }

    private var isBlinking: Bool {
        guard state == .idle || state == .speaking else { return false }
        let period = 3.7
        return time.truncatingRemainder(dividingBy: period) > period - 0.14
    }

    /// 0 (closed) … 1 (wide open), for the speaking mouth.
    private var mouthOpen: Double {
        let wordEnvelope = max(0, 1 - sinceWord / 0.28)
        let chatter = 0.55 + 0.45 * abs(sin(time * 17))
        // If no word events arrive (some voices skip them), keep a gentle chatter.
        let fallback = sinceWord > 1.5 ? 0.35 + 0.35 * abs(sin(time * 9)) : 0
        return min(1, max(wordEnvelope * chatter, fallback))
    }

    // MARK: Layers

    @ViewBuilder
    private func background(side: CGFloat) -> some View {
        switch state {
        case .listening:
            // Sound-wave rings rippling outwards.
            ForEach(0..<3) { i in
                let p = (time * 0.8 + Double(i) / 3).truncatingRemainder(dividingBy: 1)
                Circle()
                    .stroke(palette.glow, lineWidth: 2)
                    .frame(width: side * 0.6, height: side * 0.6)
                    .scaleEffect(1 + p * 0.75)
                    .opacity((1 - p) * 0.8)
            }
        case .speaking:
            Circle()
                .fill(palette.glow.opacity(0.18 + 0.12 * mouthOpen))
                .frame(width: side * 0.95, height: side * 0.95)
        default:
            EmptyView()
        }
    }

    private func blob(side: CGFloat) -> some View {
        let w = side * 0.78
        return ZStack {
            BlobShape(phase: time * 1.3, wobble: wobble)
                .fill(LinearGradient(colors: [palette.top, palette.bottom],
                                     startPoint: .top, endPoint: .bottom))
            // Glossy highlight.
            Ellipse()
                .fill(Color.white.opacity(0.35))
                .frame(width: w * 0.28, height: w * 0.14)
                .rotationEffect(.degrees(-25))
                .offset(x: -w * 0.22, y: -w * 0.26)
            face(width: w)
                .offset(y: w * 0.04)
        }
    }

    private func face(width w: CGFloat) -> some View {
        let eyeGap = w * 0.17
        let lookOffset: CGSize = state == .thinking
            ? CGSize(width: w * 0.035, height: -w * 0.045)
            : .zero
        return ZStack {
            // Cheeks
            HStack(spacing: w * 0.42) {
                Ellipse().fill(palette.cheek.opacity(state == .error ? 0.25 : 0.55))
                Ellipse().fill(palette.cheek.opacity(state == .error ? 0.25 : 0.55))
            }
            .frame(width: w * 0.72, height: w * 0.07)
            .offset(y: w * 0.09)

            // Eyes
            HStack(spacing: eyeGap) {
                eye(width: w, mirrored: false)
                eye(width: w, mirrored: true)
            }
            .offset(lookOffset)
            .offset(y: -w * 0.04)

            // Mouth
            mouth(width: w)
                .offset(y: w * 0.13)
        }
    }

    @ViewBuilder
    private func eye(width w: CGFloat, mirrored: Bool) -> some View {
        let size = w * (state == .listening ? 0.15 : 0.12)
        switch state {
        case .error:
            // Tired, droopy slits.
            Capsule()
                .fill(palette.ink)
                .frame(width: size * 1.1, height: size * 0.28)
                .rotationEffect(.degrees(mirrored ? 18 : -18))
                .frame(width: size, height: size)
        case .thinking:
            // Half-closed, looking up and to the side.
            ZStack {
                Ellipse().fill(palette.ink)
                    .frame(width: size, height: size * 0.75)
                Circle().fill(Color.white.opacity(0.9))
                    .frame(width: size * 0.3, height: size * 0.3)
                    .offset(x: size * 0.18, y: -size * 0.14)
            }
            .frame(width: size, height: size)
        default:
            ZStack {
                Ellipse().fill(palette.ink)
                    .frame(width: size, height: isBlinking ? size * 0.12 : size * 1.18)
                if !isBlinking {
                    Circle().fill(Color.white.opacity(0.95))
                        .frame(width: size * 0.36, height: size * 0.36)
                        .offset(x: size * 0.16, y: -size * 0.22)
                }
            }
            .frame(width: size, height: size * 1.2)
        }
    }

    @ViewBuilder
    private func mouth(width w: CGFloat) -> some View {
        switch state {
        case .idle:
            ArcShape(curve: 0.9)
                .stroke(palette.ink, style: StrokeStyle(lineWidth: max(2, w * 0.025), lineCap: .round))
                .frame(width: w * 0.16, height: w * 0.06)
        case .listening:
            Ellipse()
                .fill(palette.ink)
                .frame(width: w * 0.07, height: w * 0.08)
        case .thinking:
            Capsule()
                .fill(palette.ink)
                .frame(width: w * 0.09, height: max(2, w * 0.025))
                .offset(x: w * 0.05)
        case .speaking:
            ZStack(alignment: .bottom) {
                Ellipse().fill(palette.ink)
                Ellipse().fill(palette.cheek)
                    .frame(width: w * 0.08, height: w * 0.035 * mouthOpen)
            }
            .frame(width: w * 0.15, height: w * (0.025 + 0.09 * mouthOpen))
        case .error:
            ArcShape(curve: -0.9)
                .stroke(palette.ink, style: StrokeStyle(lineWidth: max(2, w * 0.025), lineCap: .round))
                .frame(width: w * 0.14, height: w * 0.05)
        }
    }

    @ViewBuilder
    private func foreground(side: CGFloat) -> some View {
        switch state {
        case .thinking:
            // Three dots circling above the head.
            ForEach(0..<3) { i in
                let a = time * 2.4 + Double(i) * 2 * .pi / 3
                Circle()
                    .fill(palette.glow)
                    .frame(width: side * 0.07, height: side * 0.07)
                    .opacity(0.55 + 0.45 * sin(a))
                    .offset(x: CGFloat(cos(a)) * side * 0.16,
                            y: -side * 0.42 + CGFloat(sin(a)) * side * 0.04)
            }
        case .error:
            // A worried drop of sweat.
            Circle()
                .fill(Color(red: 0.55, green: 0.80, blue: 1.0))
                .frame(width: side * 0.07, height: side * 0.07)
                .overlay(
                    Rectangle()
                        .fill(Color(red: 0.55, green: 0.80, blue: 1.0))
                        .frame(width: side * 0.05, height: side * 0.05)
                        .rotationEffect(.degrees(45))
                        .offset(y: -side * 0.022)
                )
                .offset(x: side * 0.28, y: -side * 0.22 + CGFloat((time * 0.6).truncatingRemainder(dividingBy: 1)) * side * 0.06)
        default:
            EmptyView()
        }
        if charging {
            Image(systemName: "bolt.fill")
                .font(.system(size: side * 0.12, weight: .bold))
                .foregroundColor(.yellow)
                .offset(x: side * 0.34, y: side * 0.30)
        }
    }

    private var accessibilityText: String {
        switch state {
        case .idle: return "Character is resting. Tap to talk."
        case .listening: return "Character is listening."
        case .thinking: return "Character is thinking."
        case .speaking: return "Character is speaking."
        case .error: return "Something went wrong."
        }
    }
}

/// Wraps `CharacterView` in a timeline so it animates on its own.
///
/// watchOS8: `TimelineView(.animation(minimumInterval:paused:))` is watchOS 8+.
/// To be kind to the Series 3 CPU and battery it runs at 20 fps only while the
/// character listens or speaks, 10 fps otherwise, and pauses when the screen
/// isn't visible (app inactive, or Settings pushed on top).
struct LiveCharacterView: View {
    let state: CharacterState
    let palette: Palette
    /// The pet's frames by state, from its art pack; states without frames use the blob.
    var animations: [CharacterState: FrameAnimation] = [:]
    @ObservedObject var mouth: MouthClock
    var charging: Bool = false

    @Environment(\.scenePhase) private var scenePhase
    @State private var isVisible = true

    private var frameInterval: Double {
        if let frames = animations[state], frames.count > 0 {
            // Rendered loops redraw only at their own frame rate (6-12 fps); a
            // single still moves with the bob below, which needs 15 fps to look smooth.
            return 1.0 / (frames.isLoop ? frames.fps : max(frames.fps, 15))
        }
        return state == .speaking || state == .listening ? 1.0 / 20.0 : 1.0 / 10.0
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: frameInterval,
                                paused: !isVisible || scenePhase != .active)) { context in
            let now = context.date
            let time = now.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3600)
            if let frames = animations[state], frames.count > 0 {
                let sinceWord = now.timeIntervalSince(mouth.lastWordAt)
                if frames.isLoop {
                    // Rendered loop: the motion is in the frames.
                    if let image = frames.image(PetLoop.index(state: state, frames: frames, time: time, sinceWord: sinceWord)) {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                            .opacity(state == .error ? 0.8 : 1)
                    }
                } else if let image = frames.image(0) {
                    // A single still: a light scale and bob per state.
                    let motion = PetMotion(state: state, time: time, sinceWord: sinceWord)
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .scaleEffect(x: motion.scaleX, y: motion.scaleY, anchor: .bottom)
                        .rotationEffect(.degrees(motion.tilt), anchor: .bottom)
                        .offset(y: motion.lift)
                        .opacity(state == .error ? 0.75 : 1)
                }
            } else {
                CharacterView(state: state,
                              basePalette: palette,
                              time: time,
                              sinceWord: now.timeIntervalSince(mouth.lastWordAt),
                              charging: charging)
            }
        }
        .onAppear { isVisible = true }
        .onDisappear { isVisible = false }
    }
}

/// Which frame of a rendered loop to show. Most states loop at their frame
/// rate; speaking plays its squash once per word the voice says, and rests on
/// the first frame between words (or chatters along if the voice sends no word
/// events).
enum PetLoop {
    static func index(state: CharacterState, frames: FrameAnimation, time: Double, sinceWord: Double) -> Int {
        guard state == .speaking else { return Int(time * frames.fps) }
        let squash = Double(frames.count) / frames.fps
        if sinceWord < squash { return Int(sinceWord * frames.fps) }
        return sinceWord > 1.5 ? Int(time * frames.fps) : 0
    }
}

/// The light movement given to a pet's single still (pets without rendered
/// loops): a slow breathing bob when idle, perking up when listening, a sway
/// when thinking, a squash on each spoken word and a droop on errors.
struct PetMotion {
    var scaleX: CGFloat = 1
    var scaleY: CGFloat = 1
    var tilt: Double = 0
    var lift: CGFloat = 0

    init(state: CharacterState, time: Double, sinceWord: Double) {
        let breath = sin(time * 2 * .pi / 3.2)  // one breath every 3.2 s
        switch state {
        case .idle:
            scaleY = 1 + 0.025 * breath
            scaleX = 1 - 0.012 * breath
            lift = -2 * CGFloat(max(0, breath))
        case .listening:
            let perk = sin(time * 2 * .pi / 1.2)
            scaleY = 1.04 + 0.015 * perk
            scaleX = 1.0
            lift = -3
        case .thinking:
            tilt = 4 * sin(time * 2 * .pi / 2.4)
            scaleY = 1 + 0.01 * breath
        case .speaking:
            // Squash right after each word, settling back within ~0.25 s.
            let beat = max(0, 1 - sinceWord / 0.25)
            scaleY = 1 + 0.045 * beat
            scaleX = 1 - 0.02 * beat
            lift = -3 * CGFloat(beat)
        case .error:
            scaleY = 0.96
            scaleX = 1.02
            tilt = -3
        }
    }
}

struct CharacterView_Previews: PreviewProvider {
    static var previews: some View {
        ForEach(CharacterState.allCases, id: \.self) { state in
            CharacterView(state: state, basePalette: Pet.fallback.palette, time: 1.0, sinceWord: 0.1)
                .previewDisplayName(state.rawValue)
        }
    }
}
