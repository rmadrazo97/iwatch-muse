import SwiftUI

/// Your pet: its picture, name and personality, with rename and change pet.
/// Also reached from Settings → Pet.
struct MyPetView: View {
    @EnvironmentObject private var settings: PipSettings
    @EnvironmentObject private var pets: PetStore
    @State private var showsPicker = false

    private var pet: Pet { pets.pet(id: settings.petID) ?? Pet.fallback }

    var body: some View {
        Form {
            Section {
                VStack(spacing: 2) {
                    PetPortraitView(palette: pet.palette, animations: pets.animations)
                        .frame(height: 64)
                    Text(settings.displayName).font(.headline)
                    Text(settings.displayName == pet.defaultName ? pet.tagline : "\(pet.defaultName) · \(pet.tagline)")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
            }
            Section(header: Text("Name")) {
                // watchOS8: tapping the field opens the dictation / scribble / keyboard sheet.
                TextField("Name", text: $settings.characterName)
            }
            Section {
                NavigationLink(destination: PetPickerView(onDone: { showsPicker = false }), isActive: $showsPicker) {
                    Label("Change pet", systemImage: "arrow.left.arrow.right")
                }
            }
        }
        .navigationTitle("My pet")
    }
}
