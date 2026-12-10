import SwiftUI
import WatchKit

/// First run (and Settings → Pet): swipe or turn the Digital Crown through the
/// pets, tap one to choose it, then give it a name.
///
/// watchOS8: `TabView` with `.page` style, `digitalCrownRotation` and
/// `TextField` (which opens the system dictation / scribble sheet) are all
/// watchOS 7/8 APIs.
struct PetPickerView: View {
    @EnvironmentObject private var settings: MuseSettings
    @EnvironmentObject private var pets: PetStore
    /// Called after the pet is chosen and named.
    var onDone: () -> Void = {}

    @State private var selection = 0
    @State private var crown = 0.0
    @State private var chosen: Pet?

    var body: some View {
        content
            .onDisappear { pets.dropThumbs() }
    }

    @ViewBuilder
    private var content: some View {
        if let pet = chosen {
            PetNamingView(pet: pet, still: pets.thumbs[pet.id],
                          onBack: { chosen = nil }, onDone: { name in finish(pet: pet, name: name) })
        } else {
            picker
        }
    }

    private var picker: some View {
        TabView(selection: $selection) {
            ForEach(Array(pets.catalog.enumerated()), id: \.element.id) { index, pet in
                PetCard(pet: pet, still: pets.thumbs[pet.id], isCurrent: index == selection)
                    .contentShape(Rectangle())
                    .onTapGesture { choose(pet) }
                    .tag(index)
            }
        }
        .tabViewStyle(.page)
        .focusable()
        .digitalCrownRotation($crown, from: 0, through: Double(max(0, pets.catalog.count - 1)), by: 1,
                              sensitivity: .low, isContinuous: false, isHapticFeedbackEnabled: true)
        .onChange(of: crown) { value in
            let index = Int(value.rounded())
            if index != selection { withAnimation { selection = index } }
        }
        .onChange(of: selection) { index in
            if Int(crown.rounded()) != index { crown = Double(index) }
        }
        .onAppear {
            // Start on the current pet when changing it from Settings.
            if let index = pets.catalog.firstIndex(where: { $0.id == settings.petID }) {
                selection = index
                crown = Double(index)
            }
            #if DEBUG
            runDemoHooks()
            #endif
        }
        .navigationTitle("Pick a pet")
        // The pets' stills come from the relay; offline they stay blobs in their colours.
        .task { await pets.loadThumbs(client: settings.relayClient()) }
    }

    #if DEBUG
    /// Debug-only hooks to drive the picker from `simctl launch` (no taps there):
    /// `-demoPetPage 4` shows a page, `-demoChoosePet sunny` taps a pet and
    /// `-demoPetName "Sparky"` (with -demoChoosePet) finishes naming.
    private func runDemoHooks() {
        let args = UserDefaults.standard
        if args.object(forKey: "demoPetPage") != nil {
            selection = min(max(0, args.integer(forKey: "demoPetPage")), pets.catalog.count - 1)
            crown = Double(selection)
        }
        guard let id = args.string(forKey: "demoChoosePet"), let pet = pets.pet(id: id) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            choose(pet)
            if let name = args.string(forKey: "demoPetName") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { finish(pet: pet, name: name) }
            }
        }
    }
    #endif

    private func choose(_ pet: Pet) {
        WKInterfaceDevice.current().play(.click)
        chosen = pet
    }

    private func finish(pet: Pet, name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        settings.characterName = String((trimmed.isEmpty ? pet.defaultName : trimmed).prefix(20))
        settings.petID = pet.id
        WKInterfaceDevice.current().play(.success)
        // Fetch only this pet's art; the blob in its colours shows until then (or offline).
        let client = settings.relayClient()
        Task { await pets.download(petID: pet.id, client: client) }
        onDone()
    }
}

/// One page of the picker: the pet (its still, or the blob in its colours), its name and tagline.
private struct PetCard: View {
    let pet: Pet
    let still: UIImage?
    let isCurrent: Bool

    var body: some View {
        VStack(spacing: 2) {
            // Only the page on screen moves, to spare the Series 3.
            Group {
                if isCurrent {
                    LiveCharacterView(state: .idle, palette: pet.palette,
                                      animations: still.map { [.idle: FrameAnimation(images: [$0], fps: 1)] } ?? [:],
                                      mouth: MouthClock())
                } else if let still = still {
                    Image(uiImage: still).resizable().scaledToFit()
                } else {
                    CharacterView(state: .idle, basePalette: pet.palette, time: 1, sinceWord: 9)
                }
            }
            .frame(height: WKInterfaceDevice.current().screenBounds.height * 0.42)
            Text(pet.defaultName).font(.headline)
            Text(pet.tagline).font(.footnote).foregroundColor(.secondary).lineLimit(1)
            Text("Tap to choose").font(.footnote).foregroundColor(Color(hex: pet.colors.bottom))
        }
    }
}

/// Second step: name the pet. The field opens the system input sheet
/// (dictation, scribble or keyboard); the pet's own name is suggested.
struct PetNamingView: View {
    let pet: Pet
    var still: UIImage?
    var onBack: () -> Void
    var onDone: (String) -> Void
    @State private var name: String

    init(pet: Pet, still: UIImage?, onBack: @escaping () -> Void, onDone: @escaping (String) -> Void) {
        self.pet = pet
        self.still = still
        self.onBack = onBack
        self.onDone = onDone
        _name = State(initialValue: pet.defaultName)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 6) {
                Group {
                    if let still = still {
                        Image(uiImage: still).resizable().scaledToFit()
                    } else {
                        CharacterView(state: .speaking, basePalette: pet.palette, time: 1, sinceWord: 0.05)
                    }
                }
                .frame(height: WKInterfaceDevice.current().screenBounds.height * 0.3)
                Text("Name your pet").font(.headline)
                TextField(pet.defaultName, text: $name)
                Button("Done") { onDone(name) }
                    .foregroundColor(Color(hex: pet.colors.bottom))
                Button("Back") { onBack() }
                    .font(.footnote)
            }
        }
        .navigationTitle(pet.defaultName)
    }
}
