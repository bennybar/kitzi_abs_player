import SwiftUI
import UIKit

/// The shape-shifting play button's outline: a rounded square (paused) morphing
/// into a scalloped "cookie" (playing). Animatable, so it springs between them.
nonisolated struct MorphShape: Shape {
    /// 0 = rounded square, 1 = cookie.
    var t: Double
    var animatableData: Double { get { t } set { t = newValue } }

    func path(in rect: CGRect) -> Path {
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let r = min(rect.width, rect.height) / 2
        var p = Path()
        let n = 240
        for i in 0...n {
            let a = Double(i) / Double(n) * 2 * .pi
            // Squircle (superellipse, n=4) radius at this angle.
            let sq = 1 / pow(pow(abs(cos(a)), 4) + pow(abs(sin(a)), 4), 0.25)
            // 9 scallops.
            let cookie = 0.9 + 0.1 * cos(9 * a - .pi / 2)
            let rr = r * ((1 - t) * min(sq, 1.0) * 0.97 + t * cookie)
            let pt = CGPoint(x: c.x + rr * cos(a), y: c.y + rr * sin(a))
            if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
        }
        p.closeSubpath()
        return p
    }
}

/// Play/pause: morphing Liquid Glass (setting on, the default) or a plain circle.
struct PlayPauseButton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var size: CGFloat
    @Environment(AppSettings.self) private var settings
    @Environment(Player.self) private var player

    var body: some View {
        let morph = settings.expressivePlayButton
        Button { Haptics.tap(); player.togglePlay() } label: {
            ZStack {
                if player.preparing {
                    ProgressView().controlSize(size > 60 ? .large : .regular).tint(.white)
                } else {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: size * 0.4, weight: .semibold))
                        .contentTransition(.symbolEffect(.replace))
                        .foregroundStyle(.white)
                }
            }
            .frame(width: size, height: size)
            .background {
                if morph {
                    MorphShape(t: player.isPlaying ? 1 : 0).fill(Color.accentColor.gradient)
                } else {
                    Circle().fill(Color.accentColor.gradient)
                }
            }
            .glassEffect(.regular.interactive(), in: morph ? AnyShape(MorphShape(t: player.isPlaying ? 1 : 0)) : AnyShape(Circle()))
        }
        .buttonStyle(.plain)
        // No bouncy morph with Reduce Motion.
        .animation(reduceMotion ? .easeInOut(duration: 0.15) : .spring(response: 0.5, dampingFraction: 0.6), value: player.isPlaying)
        .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
    }
}

struct ToastView: View {
    @Environment(Toast.self) private var toast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        if let t = toast.current {
            HStack(spacing: 12) {
                Text(t.text).font(.subheadline).lineLimit(2)
                if let action = t.action {
                    Spacer(minLength: 4)
                    Button(action) { t.run?(); withAnimation(.kitzi) { toast.current = nil } }
                        .font(.subheadline.weight(.semibold))
                }
            }
            .padding(.horizontal, 18).padding(.vertical, 14)
            .glassEffect(.regular, in: Capsule())
            .padding(.horizontal, 16)
            .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            .id(t.id)
        }
    }
}

/// A library row: cover with progress, title, series, author, narrator, duration, state.
struct BookRow: View {
    let book: Book
    /// The cover zooms into the book's page (see ZoomBookLink).
    var zoomID: String? = nil
    /// Goes after the length ("9h 7m · 531 MB").
    var detail: String? = nil
    /// The "downloaded" mark (off where every row is a download).
    var showDownloaded = true
    @Environment(\.coverZoom) private var zoom
    @Environment(LibraryStore.self) private var library
    @Environment(Downloads.self) private var downloads
    @Environment(AppSettings.self) private var settings

    var body: some View {
        let p = library.progress[book.id]
        HStack(spacing: 14) {
            CoverImage(book: book)
                .frame(width: 68, height: 68)
                // The progress sits inside the cover (an overlay can't widen it).
                .overlay(alignment: .bottom) {
                    if let p, p.progress > 0, !p.isFinished {
                        GeometryReader { g in
                            ZStack(alignment: .leading) {
                                Rectangle().fill(.black.opacity(0.45))
                                Rectangle().fill(Color.accentColor).frame(width: g.size.width * min(max(p.progress, 0), 1))
                            }
                        }
                        .frame(height: 4)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .coverZoomSource(zoomID ?? "", zoomID == nil ? nil : zoom, radius: 12)
            VStack(alignment: .leading, spacing: 3) {
                Text(book.title).font(.headline).lineLimit(2)
                if let s = book.seriesLabel, !(settings.hideSeriesWhenSameAsAuthor && book.series == book.author) {
                    Text(s).font(.subheadline).foregroundStyle(Color.accentColor).lineLimit(1)
                }
                if let a = book.author { Text(a).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
                HStack(spacing: 5) {
                    Text([book.durationSec.map { Format.hm($0) }, detail].compactMap { $0 }.joined(separator: " · "))
                    if showDownloaded, downloads.isDownloaded(book.id) {
                        Image(systemName: "arrow.down.circle.fill").foregroundStyle(Color.accentColor)
                            .accessibilityLabel("Downloaded")
                    }
                    if p?.isFinished == true {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityLabel("Finished")
                    }
                }
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }
}

struct BookGridCell: View {
    let book: Book
    @Environment(LibraryStore.self) private var library
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            CoverImage(book: book)
                .aspectRatio(1, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(alignment: .bottom) {
                    if let p = library.progress[book.id], p.progress > 0, !p.isFinished {
                        ProgressView(value: p.progress).tint(.accentColor).padding(8)
                    }
                }
            Text(book.title).font(.subheadline.weight(.semibold)).lineLimit(1)
            Text(book.author ?? " ").font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
    }
}

/// A section title with an icon, like the Android home screen.
struct SectionHeader: View {
    var icon: String
    var title: String
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon).font(.subheadline.weight(.semibold))
                .frame(width: 34, height: 34)
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            Text(title).font(.title2.weight(.bold))
            Spacer()
        }
        .padding(.horizontal, 16)
    }
}

/// A details row's label and value: side by side, or the label above from XX
/// Large text up (the label's fixed column cut "Publisher" short there).
struct LabelValue<Value: View>: View {
    let label: String
    @ViewBuilder var value: Value
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let stacked = typeSize >= .xxLarge
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
        layout {
            Text(label).foregroundStyle(.secondary).frame(width: stacked ? nil : 84, alignment: .leading)
            value
        }
    }
}

/// Audible star rating (tap opens Audible when enabled).
struct StarsView: View {
    let book: Book
    @State private var rating: AudibleRating.Result?
    @Environment(AppSettings.self) private var settings

    var body: some View {
        // A ZStack with a placeholder, not an empty Group: SwiftUI never runs the
        // .task of a view with nothing in it, so the lookup never started.
        // The saved rating shows in the first frame (it used to appear a moment later
        // and push the page down).
        let r0 = rating ?? AudibleRating.shared.cached(book.id)
        ZStack(alignment: .leading) {
            Color.clear.frame(width: 1, height: 1)
            if let r = r0 {
                Button {
                    if settings.audibleLink, let u = URL(string: "https://www.audible.\(AudibleCatalog.domain(settings.audibleStore))/pd/\(r.asin)") { UIApplication.shared.open(u) }
                } label: {
                    HStack(spacing: 4) {
                        ForEach(0..<5) { i in
                            let v = r.stars - Double(i)
                            Image(systemName: v >= 0.75 ? "star.fill" : (v >= 0.25 ? "star.leadinghalf.filled" : "star"))
                        }
                        .foregroundStyle(.orange)
                        Text(String(format: "%.1f", r.stars)).fontWeight(.semibold)
                        Text("(\(r.count.formatted(.number.notation(.compactName))))").foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .task(id: book.id) {
            // (Not cleared first: the saved one stays while a fresher one is looked up.)
            let fresh = await AudibleRating.shared.rating(for: book)
            if fresh?.stars != rating?.stars || fresh?.count != rating?.count { withAnimation(.kitzi) { rating = fresh } }
        }
    }
}

/// The app's screen background: the system one, with the soft accent wash at the
/// top when Settings → Background Gradient is on (fainter in dark mode).
struct KitziBackground: ViewModifier {
    var grouped = false
    @Environment(AppSettings.self) private var settings
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content
            .scrollContentBackground(.hidden)
            .background {
                ZStack(alignment: .top) {
                    (grouped ? Color(.systemGroupedBackground) : Color(.systemBackground))
                    if settings.homeGradient {
                        LinearGradient(colors: [Color.accentColor.opacity(scheme == .dark ? 0.16 : 0.22),
                                                Color.accentColor.opacity(scheme == .dark ? 0.04 : 0.06), .clear],
                                       startPoint: .top, endPoint: .bottom)
                            .frame(height: 460)
                    }
                }
                .ignoresSafeArea()
            }
    }
}

extension View {
    func kitziBackground(grouped: Bool = false) -> some View { modifier(KitziBackground(grouped: grouped)) }
}

// MARK: loading placeholders

/// A gentle pulse for placeholders (still with Reduce Motion).
private struct Pulsing: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dim = false

    func body(content: Content) -> some View {
        content
            .opacity(dim ? 0.45 : 1)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { dim = true }
            }
    }
}

/// A grey block where something is loading, the size of what's coming, so the
/// page doesn't jump when it arrives.
struct LoadingBlock: View {
    var height: CGFloat
    var radius: CGFloat = 22

    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(.quaternary)
            .frame(maxWidth: .infinity).frame(height: height)
            .modifier(Pulsing())
            .accessibilityLabel("Loading")
    }
}

/// A grey stand-in for a book row (cover and three lines) while a list loads.
struct LoadingRow: View {
    var cover: CGFloat = 64

    var body: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: cover * 0.12, style: .continuous).fill(.quaternary).frame(width: cover, height: cover)
            VStack(alignment: .leading, spacing: 7) {
                Capsule().fill(.quaternary).frame(width: 180, height: 12)
                Capsule().fill(.quaternary).frame(width: 120, height: 10)
                Capsule().fill(.quaternary).frame(width: 150, height: 10)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .modifier(Pulsing())
        .accessibilityHidden(true)
    }
}

/// A tap in the hand for something that finished (or failed): the actions
/// that otherwise only show a toast.
extension Animation {
    /// The app's quick animation for things that expand, collapse or arrive: a
    /// short fade with Reduce Motion, else snappy.
    static var kitzi: Animation { UIAccessibility.isReduceMotionEnabled ? .easeInOut(duration: 0.15) : .snappy }
}

enum Haptics {
    static func success() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
    static func failure() { UINotificationFeedbackGenerator().notificationOccurred(.error) }
    static func tap() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
}
