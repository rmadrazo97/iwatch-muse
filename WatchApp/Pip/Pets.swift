import ImageIO
import SwiftUI
import UIKit

/// Body colours of a pet, as "#RRGGBB" strings from the manifest.
struct PetColors: Codable, Hashable {
    let top: String
    let bottom: String
    let cheek: String
    let ink: String
    let glow: String
}

/// One pet from the catalog (`relay/pets/pets.json`, bundled with the app and
/// refreshed from `GET /pets`). Unknown manifest fields are ignored.
struct Pet: Codable, Identifiable, Hashable {
    let id: String
    let defaultName: String
    let tagline: String
    let voice: String
    let colors: PetColors
    let packVersion: Int
    /// From `GET /pets`: the relay has a picker still for this pet.
    var hasThumb: Bool? = nil
    /// From the bundled manifest: the still's path (only its presence matters here).
    var thumb: String? = nil

    var palette: Palette { Palette(colors: colors) }
    var showsThumb: Bool { hasThumb ?? (thumb != nil) }

    /// Used if the catalog can't be read at all.
    static let fallback = Pet(id: "pip", defaultName: "Pip", tagline: "Cheerful and curious", voice: "af_heart",
                              colors: PetColors(top: "#9EF2D6", bottom: "#33BDA8", cheek: "#FF8C9E", ink: "#142933", glow: "#8CFFE6"),
                              packVersion: 1)
}

/// A pet's art pack from `GET /pets/<id>/pack`: frame sets per state, frames inlined as base64.
struct PetPack: Codable {
    struct FrameSet: Codable {
        let frameCount: Int
        let fps: Double
        let frames: [String]
    }

    struct Turntable: Codable {
        let frameCount: Int
        let frames: [String]
    }

    struct Manifest: Codable {
        let id: String
        let packVersion: Int
        let states: [String: FrameSet]
        /// Views around the pet, front first, turning right. Older packs have none.
        let turntable: Turntable?
    }

    let formatVersion: Int
    let pet: Manifest
    let frames: [String: String]
}

/// One state's loop, or the turntable: frames drawn on demand.
///
/// A rendered pack has about 80 frames at 256 px, about 20 MB if all were
/// decoded at once, so the frames stay JPEG bytes (about 1 MB) and only the few
/// on screen are decoded (see `FrameSource`).
struct FrameAnimation {
    let fps: Double
    let count: Int
    private let frame: (Int) -> UIImage?

    /// A loop of the pack's frames.
    init(paths: [String], fps: Double, source: FrameSource) {
        self.fps = fps
        count = paths.count
        frame = { source.image(paths[$0]) }
    }

    /// Stills already in memory (the picker's thumbnails).
    init(images: [UIImage], fps: Double) {
        self.fps = fps
        count = images.count
        frame = { images[$0] }
    }

    /// The frame at `index`, wrapping around.
    func image(_ index: Int) -> UIImage? {
        guard count > 0 else { return nil }
        return frame(((index % count) + count) % count)
    }

    /// Rendered loops carry their own motion; a single still gets the watch's light bob.
    var isLoop: Bool { count > 1 }
}

/// The chosen pet's frames as JPEG/PNG bytes, decoded when drawn and kept in a
/// small cache: about 4 MB at most, enough for the longest state loop.
final class FrameSource {
    private let files: [String: Data]
    private var cache: [String: UIImage] = [:]
    private var recent: [String] = []
    private let limit = 16

    init(files: [String: Data]) {
        self.files = files
    }

    func has(_ path: String) -> Bool { files[path] != nil }

    func image(_ path: String) -> UIImage? {
        if let hit = cache[path] {
            if recent.last != path {
                recent.removeAll { $0 == path }
                recent.append(path)
            }
            return hit
        }
        guard let data = files[path], let image = FrameSource.decode(data) else { return nil }
        if recent.count >= limit { cache[recent.removeFirst()] = nil }
        cache[path] = image
        recent.append(path)
        return image
    }

    /// Decodes now (not lazily at draw time), so the cache holds the bitmap and
    /// dropping it frees the memory.
    private static func decode(_ data: Data) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        else { return nil }
        return UIImage(cgImage: image)
    }
}

/// The pet catalog and the chosen pet's art.
///
/// Keeps the Series 3 light: the catalog is a few KB of names and colours, and
/// only the chosen pet's pack is stored (one file in Application Support). With
/// no pack, or a pack without frames (the placeholder pets), the character is
/// drawn with SwiftUI in the pet's colours.
@MainActor
final class PetStore: ObservableObject {
    @Published private(set) var catalog: [Pet]
    /// Frames of the chosen pet by state, when its pack has art.
    @Published private(set) var animations: [CharacterState: FrameAnimation] = [:]
    /// The chosen pet's turntable (front, then turning right), scrubbed with the Digital Crown.
    @Published private(set) var turntable: FrameAnimation?
    /// Picker stills by pet id. Only held while the picker is open (about 100 KB each decoded).
    @Published private(set) var thumbs: [String: UIImage] = [:]
    private var cachedPackID: String?
    private var cachedPackVersion: Int?

    private let packURL: URL = {
        let dir = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                appropriateFor: nil, create: true)) ?? FileManager.default.temporaryDirectory
        return dir.appendingPathComponent("pet-pack.json")
    }()

    init() {
        catalog = PetStore.bundledCatalog()
        loadCachedPack()
    }

    func pet(id: String?) -> Pet? {
        catalog.first { $0.id == id }
    }

    /// Refreshes the catalog from the relay and makes sure the chosen pet's pack is current.
    func refresh(client: RelayClient, chosen petID: String?) async {
        if let pets = try? await client.pets(), !pets.isEmpty {
            catalog = pets
        }
        guard let petID = petID, let pet = pet(id: petID) else { return }
        if cachedPackID != petID || cachedPackVersion != pet.packVersion {
            await download(petID: petID, client: client)
        }
    }

    /// Fetches the picker stills the relay has, a few KB each. Without the relay
    /// the picker keeps drawing each pet as the blob in its colours.
    func loadThumbs(client: RelayClient) async {
        if let pets = try? await client.pets(), !pets.isEmpty {
            catalog = pets
        }
        for pet in catalog where pet.showsThumb && thumbs[pet.id] == nil {
            guard let data = try? await client.petThumb(id: pet.id), let image = UIImage(data: data) else { continue }
            thumbs[pet.id] = image
        }
    }

    /// Frees the picker stills when the picker closes.
    func dropThumbs() {
        thumbs = [:]
    }

    /// Downloads one pet's pack and replaces the cached one (only one pet is kept).
    func download(petID: String, client: RelayClient) async {
        guard let data = try? await client.petPack(id: petID),
              let pack = try? JSONDecoder().decode(PetPack.self, from: data),
              pack.pet.id == petID else {
            // Keep drawing the blob in the pet's colours.
            if cachedPackID != petID { clearPack() }
            return
        }
        try? data.write(to: packURL, options: .atomic)
        apply(pack)
    }

    private func loadCachedPack() {
        guard let data = try? Data(contentsOf: packURL),
              let pack = try? JSONDecoder().decode(PetPack.self, from: data) else { return }
        apply(pack)
    }

    private func clearPack() {
        try? FileManager.default.removeItem(at: packURL)
        cachedPackID = nil
        cachedPackVersion = nil
        animations = [:]
        turntable = nil
    }

    private func apply(_ pack: PetPack) {
        // Keep the compressed bytes; frames are decoded only when drawn.
        let source = FrameSource(files: pack.frames.compactMapValues { Data(base64Encoded: $0) })
        var loops: [CharacterState: FrameAnimation] = [:]
        for (name, set) in pack.pet.states {
            guard let state = CharacterState(rawValue: name), !set.frames.isEmpty,
                  set.frames.allSatisfy(source.has) else { continue }
            loops[state] = FrameAnimation(paths: set.frames, fps: max(1, min(30, set.fps)), source: source)
        }
        let turn = pack.pet.turntable?.frames ?? []
        cachedPackID = pack.pet.id
        cachedPackVersion = pack.pet.packVersion
        animations = loops
        turntable = !turn.isEmpty && turn.allSatisfy(source.has) ? FrameAnimation(paths: turn, fps: 1, source: source) : nil
    }

    private static func bundledCatalog() -> [Pet] {
        struct File: Decodable { let pets: [Pet] }
        guard let url = Bundle.main.url(forResource: "pets", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(File.self, from: data),
              !file.pets.isEmpty else {
            return [Pet.fallback]
        }
        return file.pets
    }
}

extension Color {
    /// "#RRGGBB" → Color; anything else is grey.
    init(hex: String) {
        let digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else {
            self = .gray
            return
        }
        self = Color(red: Double((value >> 16) & 0xFF) / 255,
                     green: Double((value >> 8) & 0xFF) / 255,
                     blue: Double(value & 0xFF) / 255)
    }
}
