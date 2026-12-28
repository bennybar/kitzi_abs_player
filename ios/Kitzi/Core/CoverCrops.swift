import SwiftUI
import UIKit

/// Per-book cover crops (zoom and position), set on the book's page and used
/// everywhere the cover shows, the player and the lock screen included. Kept on
/// this device only.
@Observable
final class CoverCrops {
    static let shared = CoverCrops()

    /// [scale] ≥ 1 zooms in; [x]/[y] move the picture, as fractions of the frame.
    struct Crop: Codable, Equatable {
        var scale: Double = 1
        var x: Double = 0
        var y: Double = 0
    }

    private(set) var crops: [String: Crop] = [:]
    private let key = "cover_crops"

    init() {
        if let d = Store.d.data(forKey: key), let c = try? JSONDecoder().decode([String: Crop].self, from: d) { crops = c }
    }

    /// Books whose cover was replaced from here, counted: shown covers load again.
    /// The server changes the book's updatedAt, which cover addresses carry, only a
    /// little later, so right away the address is the old one.
    private(set) var replaced: [String: Int] = [:]

    func coverReplaced(_ book: Book) {
        // The sizes the app asks for (lists, the book's page and player, downloads).
        for w in [600, 1000, 1200] { if let u = book.coverURL(width: w) { ImageLoader.shared.forget(u) } }
        replaced[book.id, default: 0] += 1
    }

    func set(_ id: String, _ crop: Crop?) {
        crops[id] = (crop == nil || crop == Crop()) ? nil : crop
        Store.set(try? JSONEncoder().encode(crops), key)
    }

    /// The square part of [img] the crop shows (for the lock screen artwork).
    nonisolated static func apply(_ c: Crop, to original: UIImage) -> UIImage {
        // Crop in the picture as shown (EXIF rotation applied), not the raw pixels.
        let img = original.imageOrientation == .up ? original
            : UIGraphicsImageRenderer(size: original.size).image { _ in original.draw(at: .zero) }
        guard let cg = img.cgImage else { return original }
        let w = Double(cg.width), h = Double(cg.height), m = min(w, h)
        let side = m / c.scale
        let cx = w / 2 - c.x * m / c.scale, cy = h / 2 - c.y * m / c.scale
        let r = CGRect(x: cx - side / 2, y: cy - side / 2, width: side, height: side).integral
        guard let out = cg.cropping(to: r) else { return img }
        return UIImage(cgImage: out, scale: img.scale, orientation: .up)
    }
}

/// Pinch to zoom and drag to move a book's cover inside the square it's shown in.
struct CoverCropSheet: View {
    let book: Book
    @Environment(\.dismiss) private var dismiss
    @State private var image: UIImage?
    @State private var crop = CoverCrops.Crop()
    @State private var baseScale = 1.0
    @State private var baseOffset = CGPoint.zero
    private let side: CGFloat = 300

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Text("Pinch to zoom, drag to move").font(.subheadline).foregroundStyle(.secondary)
                Color.clear
                    .frame(width: side, height: side)
                    .overlay {
                        if let image {
                            Image(uiImage: image).resizable().scaledToFill()
                                .frame(width: side, height: side)
                                .scaleEffect(crop.scale)
                                .offset(x: crop.x * side, y: crop.y * side)
                        } else {
                            ProgressView()
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .contentShape(Rectangle())
                    .gesture(SimultaneousGesture(
                        MagnifyGesture()
                            .onChanged { v in crop.scale = min(max(baseScale * v.magnification, 1), 4); clamp() }
                            .onEnded { _ in baseScale = crop.scale; baseOffset = CGPoint(x: crop.x, y: crop.y) },
                        DragGesture()
                            .onChanged { v in
                                crop.x = baseOffset.x + v.translation.width / side
                                crop.y = baseOffset.y + v.translation.height / side
                                clamp()
                            }
                            .onEnded { _ in baseOffset = CGPoint(x: crop.x, y: crop.y) }
                    ))
                Button("Reset") { crop = .init(); baseScale = 1; baseOffset = .zero }
                    .buttonStyle(.glass)
                    .disabled(crop == .init())
                Spacer()
            }
            .padding(.top, 24)
            .navigationTitle("Crop Cover")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        CoverCrops.shared.set(book.id, crop)
                        // The lock screen shows the new crop at once.
                        if Player.shared.nowPlaying?.book.id == book.id { Player.shared.loadArtwork(book) }
                        dismiss()
                    }
                }
            }
        }
        .task {
            crop = CoverCrops.shared.crops[book.id] ?? .init()
            if let u = Downloads.shared.localCover(book.id) ?? book.coverURL(width: 600) {
                image = await ImageLoader.shared.image(u)
                clamp()
            }
            baseScale = crop.scale; baseOffset = CGPoint(x: crop.x, y: crop.y)
        }
    }

    /// Keeps the frame covered: the picture can't be moved past its own edges.
    private func clamp() {
        guard let image, image.size.width > 0, image.size.height > 0 else { return }
        let m = min(image.size.width, image.size.height)
        let maxX = max((crop.scale * image.size.width / m - 1) / 2, 0)
        let maxY = max((crop.scale * image.size.height / m - 1) / 2, 0)
        crop.x = min(max(crop.x, -maxX), maxX)
        crop.y = min(max(crop.y, -maxY), maxY)
    }
}

/// Audible's cover for a book, full size, next to the one it has; Use saves it
/// to the server as the book's cover (the server fetches it from Audible).
struct AudibleCoverSheet: View {
    let book: Book
    @Environment(\.dismiss) private var dismiss
    @State private var url: URL?
    @State private var looked = false
    @State private var saving = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                if url == nil && looked {
                    ContentUnavailableView("No Cover on Audible", systemImage: "photo",
                                           description: Text("Audible doesn't have \(book.title), or Kitzi couldn't match it."))
                } else {
                    HStack(alignment: .top, spacing: 16) {
                        cover("Now") { CoverImage(book: book) }
                        cover("Audible") {
                            if let url { AudibleImage(url: url) } else { ProgressView() }
                        }
                    }
                    .padding(.horizontal, 20)
                    Text("Replaces the book's cover on your server, for every app and device. An adjusted crop is reset.")
                        .font(.footnote).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center).padding(.horizontal, 24)
                }
                Spacer()
            }
            .padding(.top, 24)
            .navigationTitle("Cover from Audible")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if saving { ProgressView() } else {
                        Button("Use") { Task { await save() } }.disabled(url == nil)
                    }
                }
            }
        }
        .task {
            if let asin = await AudibleRating.shared.asin(for: book),
               let req = URL(string: "\(AudibleCatalog.base)/products/\(asin)?image_sizes=2400&response_groups=media"),
               let root = try? await AudibleCatalog.get(req, ttl: 86400) {
                url = root.obj("product")?.obj("product_images")?.str("2400").flatMap(URL.init(string:))
            }
            looked = true
        }
    }

    private func cover(_ label: String, @ViewBuilder _ image: () -> some View) -> some View {
        VStack(spacing: 8) {
            image()
                .aspectRatio(1, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            Text(label).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private func save() async {
        guard let url else { return }
        saving = true
        defer { saving = false }
        let code = (try? await API.shared.send("/api/items/\(book.id)/cover", method: "POST", body: ["url": url.absoluteString]))?.0
        switch code {
        case .some(200..<300):
            // The crop was for the old picture.
            CoverCrops.shared.set(book.id, nil)
            CoverCrops.shared.coverReplaced(book)
            // A downloaded copy keeps its own cover file (offline, the lock screen).
            if let local = Downloads.shared.localCover(book.id),
               let (data, resp) = try? await URLSession.shared.data(from: url),
               (resp as? HTTPURLResponse)?.statusCode == 200, UIImage(data: data) != nil {
                try? data.write(to: local)
                ImageLoader.shared.forget(local)
            }
            // The new cover has a new address (the book's updatedAt).
            await LibraryStore.shared.refreshNewest()
            if Player.shared.nowPlaying?.book.id == book.id {
                Player.shared.loadArtwork(LibraryStore.shared.books.first { $0.id == book.id } ?? book)
            }
            Haptics.success()
            Toast.show("Cover saved to your server")
            dismiss()
        case .some(403):
            Haptics.failure()
            Toast.show("Your account isn't allowed to change covers on this server.")
        case .some(let c):
            Haptics.failure()
            Toast.show("The server didn't take it (\(c)).")
        case nil:
            Haptics.failure()
            Toast.show("Couldn't reach the server.")
        }
    }
}
