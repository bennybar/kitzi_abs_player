import SwiftUI

/// A series by name, as a navigation value.
struct SeriesRoute: Hashable {
    let name: String
    /// Audible's series, for one the server doesn't have (from a book's page).
    var ref: AudibleBook.SeriesRef? = nil
    var language: String? = nil
}

extension View {
    /// The shared push destinations — an author (String) and a series — so their
    /// links work from every tab's stack, not only the Library's.
    func kitziDestinations() -> some View { modifier(KitziDestinations()) }
}

private struct KitziDestinations: ViewModifier {
    @Environment(LibraryStore.self) private var library

    func body(content: Content) -> some View {
        content
            // A book from any tab's lists (its own zoom when the list has one: ZoomBookLink).
            .navigationDestination(for: Book.self) { BookDetailView(book: $0).countlyView("Book") }
            .navigationDestination(for: String.self) { name in AuthorDetailView(name: name).countlyView("Author") }
            .navigationDestination(for: AudibleBook.self) { AudibleBookView(book: $0).countlyView("Audible Book") }
            .navigationDestination(for: AudibleGenre.self) { AudibleGenreView(genre: $0).countlyView("Audible Genre") }
            .navigationDestination(for: AudibleListRoute.self) { AudibleListView(route: $0).countlyView("Audible List") }
            .navigationDestination(for: NarratorRoute.self) { NarratorView(name: $0.name).countlyView("Narrator") }
            .navigationDestination(for: AudibleASIN.self) { AudibleASINView(asin: $0.asin).countlyView("Audible Book") }
            .navigationDestination(for: ReleasesRoute.self) { _ in ReleasesView().countlyView("New Releases") }
            .navigationDestination(for: WhatNextRoute.self) { _ in WhatNextView().countlyView("What Next") }
            .navigationDestination(for: SeriesRoute.self) { r in
                BookListView(title: r.name, books: library.series().first { $0.name == r.name }?.books
                    ?? library.books.filter { $0.series == r.name }, series: r.name, ref: r.ref, language: r.language)
                .countlyView("Series Books")
            }
    }
}

/// An author: photo and bio from the server, then their books by series, then the rest.
struct AuthorDetailView: View {
    let name: String
    @Namespace private var zoom
    @Environment(LibraryStore.self) private var library
    @State private var info: LibraryStore.AuthorInfo?
    @State private var expanded = false
    @State private var showTitle = false

    var body: some View {
        let books = library.booksByAuthor(name)
        let bySeries = Dictionary(grouping: books.filter { $0.series != nil }) { $0.series! }
            .sorted { $0.key.localizedCaseInsensitiveCompare($1.key) == .orderedAscending }
        let others = books.filter { $0.series == nil }
        List {
            Section {
                VStack(spacing: 12) {
                    Group {
                        if let url = info?.imageURL {
                            CoverImage(book: nil, url: url)
                        } else {
                            Text(initials).font(.largeTitle.weight(.semibold)).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .background(.quaternary)
                        }
                    }
                    .frame(width: 120, height: 120)
                    .clipShape(Circle())
                    Text(name).font(.title2.weight(.bold)).multilineTextAlignment(.center)
                    Text("\(books.count) book\(books.count == 1 ? "" : "s")").foregroundStyle(.secondary)
                    if let d = info?.description, !d.isEmpty {
                        Text(BookDetailView.stripHTML(d))
                            .font(.subheadline)
                            .lineLimit(expanded ? nil : 5)
                        Button(expanded ? "Less" : "More") { withAnimation(.kitzi) { expanded.toggle() } }.font(.subheadline)
                    }
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
            }
            ForEach(bySeries, id: \.key) { series, list in
                Section(series) {
                    ForEach(list.sorted { ($0.seriesSequence ?? .infinity) < ($1.seriesSequence ?? .infinity) }) { b in
                        ZoomBookLink(book: b, source: "author-\(b.id)") { BookRow(book: b, zoomID: "author-\(b.id)") }
                    }
                }
            }
            if !others.isEmpty {
                Section(bySeries.isEmpty ? "Books" : "Other Books") {
                    ForEach(others.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }) { b in
                        ZoomBookLink(book: b, source: "author-\(b.id)") { BookRow(book: b, zoomID: "author-\(b.id)") }
                    }
                }
            }
        }
        .kitziBackground(grouped: true)
        .environment(\.coverZoom, zoom)
        // The name is on the page; in the bar once it has scrolled away (as on a book's page).
        .navigationTitle(showTitle ? name : "")
        .navigationBarTitleDisplayMode(.inline)
        .onScrollGeometryChange(for: Bool.self, of: { $0.contentOffset.y + $0.contentInsets.top > 190 }) { _, past in
            showTitle = past
        }
        .task(id: name) { info = await library.authorInfo(name) }
    }

    private var initials: String {
        name.split(separator: " ").prefix(2).compactMap { $0.first.map(String.init) }.joined()
    }
}
