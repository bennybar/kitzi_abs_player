import SwiftUI
import UIKit

/// A Material 3 Expressive carousel, ported: items sit on "keylines" (large →
/// medium → small) and change width as they move between them, the cover masked
/// to the item so a narrow item shows the middle of the art. Hero mode starts
/// with one big item and smaller ones peeking; multi-browse keeps several large.
struct KeylineCarousel<Item: Identifiable, Content: View>: View {
    let items: [Item]
    var height: CGFloat
    /// Item widths from the leading edge (e.g. large, large, medium, small).
    var keylines: (CGFloat) -> [CGFloat]
    var spacing: CGFloat = 8
    var onTap: (Item) -> Void = { _ in }
    /// VoiceOver name of an item, and the book whose long-press menu it gets.
    var label: (Item) -> String = { _ in "" }
    var menuBook: (Item) -> Book? = { _ in nil }
    /// Or the Audible book whose Shelfarr menu it gets (`shelfarrActions`).
    var audibleMenu: (Item) -> AudibleBook? = { _ in nil }
    @ViewBuilder var content: (Item, _ fullness: CGFloat) -> Content

    /// Scroll position in points, from a real (invisible) horizontal ScrollView:
    /// it gives native swiping, momentum and snapping — a custom drag gesture lost
    /// the touch to the covers' tap handling on a real device.
    @State private var scrollX: CGFloat = 0

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width - 32
            let k = keylines(width)
            let stride = (k.first ?? 100) + spacing
            // Every item can reach the first (big) keyline, the last one included.
            let maxOffset = CGFloat(max(items.count - 1, 0))
            let current = min(max(scrollX / stride, -0.35), maxOffset + 0.35)
            ZStack(alignment: .topLeading) {
                ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                    let f = frame(CGFloat(i) - current, k)
                    if f.width > 1 && f.x < width + 40 && f.x + f.width > -40 {
                        content(item, min(max((f.width - (k.last ?? 0)) / max((k.first ?? 1) - (k.last ?? 0), 1), 0), 1))
                            .frame(width: f.width, height: height)
                            .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
                            .offset(x: f.x)
                    }
                }
            }
            .frame(width: width, height: height, alignment: .topLeading)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .padding(.horizontal, 16)
            .overlay {
                // The touch surface: one invisible page per keyline step, snapping.
                ScrollView(.horizontal, showsIndicators: false) {
                    ZStack(alignment: .topLeading) {
                        HStack(spacing: 0) {
                            ForEach(0...Int(maxOffset), id: \.self) { _ in
                                Color.clear.frame(width: stride, height: height)
                            }
                            Color.clear.frame(width: max(geo.size.width - stride, 0), height: height)
                        }
                        .scrollTargetLayout()
                        // One touch target per visible cover, over where it's drawn (it
                        // scrolls with the content, so the drawn x plus the scroll):
                        // taps, the long-press menu and VoiceOver all land on the book.
                        // Inside the ScrollView, so swiping still scrolls.
                        ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                            let f = frame(CGFloat(i) - current, k)
                            if f.width > 1 && f.x < width + 40 && f.x + f.width > -40 {
                                let hit = Color.clear
                                    .frame(width: f.width, height: height)
                                    .contentShape(.interaction, Rectangle())
                                    .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 28, style: .continuous))
                                    .onTapGesture { onTap(item) }
                                    .accessibilityElement()
                                    .accessibilityLabel(label(item))
                                    .accessibilityAddTraits(.isButton)
                                    .accessibilityAction { onTap(item) }
                                    .offset(x: 16 + f.x + scrollX)
                                if let b = menuBook(item) { hit.bookContextMenu(b) }
                                else if let a = audibleMenu(item) { hit.shelfarrActions(a, preview: true) }
                                else { hit }
                            }
                        }
                    }
                }
                .scrollTargetBehavior(.viewAligned)
                .onScrollGeometryChange(for: CGFloat.self, of: { $0.contentOffset.x }) { _, x in scrollX = x }

            }
        }
        .frame(height: height)
    }

    /// Position (in keyline units, 0 = first keyline) → x and width.
    private func frame(_ p: CGFloat, _ k: [CGFloat]) -> (x: CGFloat, width: CGFloat) {
        guard !k.isEmpty else { return (0, 0) }
        var xs: [CGFloat] = []
        var x: CGFloat = 0
        for w in k { xs.append(x); x += w + spacing }
        if p < 0 {
            // Leaving on the left: shrink toward the smallest size, sliding out. Its
            // right edge stays one gap left of the item entering keyline 0.
            let t = min(-p, 1)
            return (-t * (k.last! + spacing), lerp(k[0], k.last!, t))
        }
        let i = Int(p.rounded(.down))
        if i >= k.count - 1 {
            let extra = p - CGFloat(k.count - 1)
            return (xs[k.count - 1] + extra * (k.last! + spacing), k.last!)
        }
        let t = p - CGFloat(i)
        return (lerp(xs[i], xs[i + 1], t), lerp(k[i], k[i + 1], t))
    }

    private func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }
}

/// The carousels' height: the big item's width, so a (square) cover shows whole
/// instead of losing its top and bottom. The same sum as the keylines' big item.
enum CarouselSize {
    @MainActor static var cover: CGFloat {
        let w = min(UIScreen.main.bounds.width, 500) - 32
        return min(max(w - w * 0.2 - 40 - 16, 180), 300)
    }
}

/// A cover card for a carousel: title and caption on the art, fading as the item
/// narrows (text under a shrinking item would be clipped mid-word).
struct CarouselCover: View {
    let book: Book
    var caption: String?
    var progress: Double?
    var fullness: CGFloat
    var hero: Bool = false

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            CoverImage(book: book)
            // Dark enough at the bottom that the title reads over the cover's own lettering.
            LinearGradient(stops: [.init(color: .clear, location: 0.45), .init(color: .black.opacity(0.6), location: 0.72),
                                   .init(color: .black.opacity(0.92), location: 1)], startPoint: .top, endPoint: .bottom)
                .opacity(Double(fullness))
            VStack(alignment: .leading, spacing: 2) {
                Text(book.title)
                    .font(hero ? .headline : .subheadline.weight(.semibold))
                    .lineLimit(1)
                if let caption {
                    Text(caption).font(.caption).foregroundStyle(.white.opacity(0.8)).lineLimit(1)
                }
            }
            .foregroundStyle(.white)
            .padding(12)
            .opacity(Double(max(fullness * 1.6 - 0.6, 0)))
            if let progress, progress > 0 {
                GeometryReader { g in
                    VStack {
                        Spacer()
                        ZStack(alignment: .leading) {
                            Rectangle().fill(.black.opacity(0.35))
                            Rectangle().fill(Color.accentColor).frame(width: g.size.width * progress)
                        }
                        .frame(height: 4)
                    }
                }
            }
        }
    }
}
