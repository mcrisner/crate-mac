import SwiftUI
import CrateCore

enum SearchSource: String, CaseIterable, Identifiable {
    case apple = "Apple Music", spotify = "Spotify", soundcloud = "SoundCloud"
    var id: String { rawValue }
}

enum SearchShow: Hashable { case all, songs, albums, artists }

/// Search state lives here so it survives switching screens.
@MainActor
@Observable
final class SearchModel {
    /// What results come from. Follows `picked` a moment later.
    private(set) var source: SearchSource
    /// The highlighted source, remembered across screens and launches.
    private(set) var picked: SearchSource
    private var switching: Task<Void, Never>?

    init() {
        let s = SearchSource(rawValue: UserDefaults.standard.string(forKey: "searchSource") ?? "") ?? .apple
        source = s
        picked = s
    }

    /// Saved at once. The highlight moves first and the search follows, so
    /// rebuilding the list can't hold it up; leaving Search doesn't cancel it.
    func pick(_ s: SearchSource, _ controller: QueueController) {
        guard s != picked else { return }
        picked = s
        UserDefaults.standard.set(s.rawValue, forKey: "searchSource")
        switching?.cancel()
        switching = Task {
            try? await Task.sleep(for: .milliseconds(160))
            guard !Task.isCancelled, source != picked else { return }
            source = picked
            selected = []
            warm()
            search(controller, now: true)
        }
    }

    var term = ""
    /// Which source the results on screen came from. They stay, dimmed, until
    /// the new source answers, so switching doesn't blank the page.
    var shownSource = SearchSource.apple
    var stale: Bool { shownSource != source && !isEmpty }
    var songs: [TrackMetadata] = []
    var collections: [CollectionRef] = []
    var people: [CollectionRef] = []
    var appleArtists: [AppleSearch.Artist] = []
    var searching = false
    var searched = false
    var error: String?
    var selected = Set<String>()
    var show = SearchShow.all
    private var cache: [String: Cached] = [:]
    var matches: [String: LibraryMatch] = [:]
    var path = NavigationPath()
    private var task: Task<Void, Never>?
    private var run = 0

    private struct Cached {
        var songs: [TrackMetadata], collections: [CollectionRef], people: [CollectionRef], artists: [AppleSearch.Artist]
        let at = Date()
    }

    var artistCount: Int { people.count + appleArtists.count }
    /// What's on screen: a chosen kind with no results falls back to All.
    var shown: SearchShow {
        switch show {
        case .songs where songs.isEmpty, .albums where collections.isEmpty, .artists where artistCount == 0: .all
        default: show
        }
    }

    /// Opens the Spotify or SoundCloud session before you start typing.
    /// Opens the Spotify and SoundCloud sessions in the background as soon as
    /// Search opens, so the first search on either source has no wait.
    func warm() {
        Task.detached(priority: .utility) { await SpotifySearch.warm() }
        Task.detached(priority: .utility) { await SoundCloudSearch.warm() }
    }

    var isEmpty: Bool { songs.isEmpty && collections.isEmpty && people.isEmpty && appleArtists.isEmpty }

    func clear() {
        songs = []; collections = []; people = []; appleArtists = []; selected = []; matches = [:]; error = nil; searched = false
    }

    func reset() { task?.cancel(); run += 1; searching = false; term = ""; links = []; clear() }

    /// Links typed or pasted into the search box, shown as cards like the
    /// Queue's paste box, ready to queue.
    var links: [StagedLink] = []

    /// Queues the links in the search box, then clears it.
    func queueLinks(_ controller: QueueController) {
        guard !links.isEmpty else { return }
        let previews = Dictionary(links.compactMap { s in s.preview.map { (s.link, $0) } }, uniquingKeysWith: { a, _ in a })
        if controller.add(links: links.map(\.link), previews: previews) > 0 { reset() }
    }

    func search(_ controller: QueueController, now: Bool) {
        task?.cancel()
        run += 1
        let mine = run, src = source
        let q = term.trimmingCharacters(in: .whitespacesAndNewlines)
        let found = LinkDetector.detect(in: q)
        if !found.isEmpty {
            searching = false
            clear()
            links = found.map { link in
                if let s = links.first(where: { $0.link == link }) { return s }
                let s = StagedLink(link: link)
                Task {
                    do { s.preview = try await LinkPreviewer.fetch(link) } catch { s.error = error.localizedDescription }
                    s.loading = false
                }
                return s
            }
            return
        }
        links = []
        guard !q.isEmpty else { searching = false; clear(); shownSource = src; return }
        task = Task {
            let key = src.rawValue + "|" + q.lowercased()
            var hit = cache[key]
            if let h = hit, Date().timeIntervalSince(h.at) > 600 { hit = nil }
            if hit == nil, !now {
                // Apple allows about 20 requests a minute, so it waits longest.
                try? await Task.sleep(for: .milliseconds(src == .apple ? 450 : 350))
                guard mine == run, q.count > 1 else { return }
            }
            guard mine == run else { return }
            if hit == nil { searching = true }
            do {
                var s: [TrackMetadata] = [], c: [CollectionRef] = [], p: [CollectionRef] = [], a: [AppleSearch.Artist] = []
                if let h = hit {
                    s = h.songs; c = h.collections; p = h.people; a = h.artists
                } else { switch src {
                case .apple:
                    let r = try await AppleSearch.search(q); s = r.songs; c = r.albums.map(AppleSearch.ref); a = r.artists
                case .spotify:
                    let r = try await SpotifySearch.search(q); s = r.tracks; c = r.albums; p = r.artists
                case .soundcloud:
                    let r = try await SoundCloudSearch.search(q); s = r.tracks; c = r.sets; p = r.users
                } }
                guard mine == run else { return }
                if hit == nil {
                    if cache.count > 40 { cache = [:] }
                    cache[key] = Cached(songs: s, collections: c, people: p, artists: a)
                }
                clear()
                shownSource = src
                songs = s; collections = c; people = p; appleArtists = a
                searched = true
                searching = false
                var found: [String: LibraryMatch] = [:]
                for m in s { found[m.sourceURL] = await controller.libraryMatch(m) }
                guard mine == run else { return }
                matches = found
            } catch {
                guard mine == run else { return }
                clear()
                shownSource = src
                searching = false
                self.error = error.localizedDescription
            }
        }
    }
}

/// Search Apple Music, Spotify or SoundCloud and download through the normal pipeline.
struct SearchScreen: View {
    @Environment(QueueController.self) private var controller
    @Bindable var model: SearchModel
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack(path: $model.path) {
            VStack(spacing: 0) {
                searchField.padding(16)
                SearchResults(model: model)
            }
            .navigationTitle("Search")
            .navigationDestination(for: CollectionRef.self) { ref in
                if ref.kind == .spotifyArtist { SpotifyArtistDetail(artist: ref) } else { CollectionDetail(ref: ref) }
            }
            .navigationDestination(for: AppleSearch.Artist.self) { ArtistDetail(artist: $0) }
            .toolbar {
                ToolbarItem(placement: .principal) { SourcePicker(model: model) }
                ToolbarItem(placement: .primaryAction) { DownloadSelected(model: model) }
            }
            .onAppear { focused = true; model.warm() }
        }
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").font(.title3).foregroundStyle(.secondary)
            TextField(model.source == .soundcloud ? "Tracks, sets, artists on SoundCloud, or a link" : "Songs, artists, albums, or a link", text: $model.term)
                .textFieldStyle(.plain)
                .font(.title3)
                .focused($focused)
                .onSubmit { if model.links.isEmpty { model.search(controller, now: true) } else { model.queueLinks(controller) } }
                .onChange(of: model.term) { _, _ in model.search(controller, now: false) }
            ProgressView().controlSize(.small).opacity(model.searching ? 1 : 0)
            if !model.links.isEmpty {
                Button(model.links.count > 1 ? "Add \(model.links.count) to Queue" : "Add to Queue") { model.queueLinks(controller) }
                    .buttonStyle(.borderedProminent)
                    .disabled(!controller.ready || model.links.contains { $0.failed })
                    .fixedSize()
            }
            if !model.term.isEmpty {
                Button { model.reset(); focused = true } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .help("Clear search")
            }
        }
        .padding(14)
        .glassPanel(cornerRadius: 18)
    }
}

private struct SourcePicker: View {
    @Environment(QueueController.self) private var controller
    let model: SearchModel

    var body: some View {
        Picker("Search in", selection: Binding(get: { model.picked }, set: { model.pick($0, controller) })) {
            ForEach(SearchSource.allCases) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
    }
}

private struct DownloadSelected: View {
    @Environment(QueueController.self) private var controller
    let model: SearchModel

    var body: some View {
        if !model.selected.isEmpty {
            Button {
                controller.enqueue(model.songs.filter { model.selected.contains($0.sourceURL) })
                model.selected = []
            } label: {
                Label("Download \(model.selected.count) Selected", systemImage: "arrow.down.circle").toolbarLabel()
            }
        }
    }
}

private struct SearchResults: View {
    @Environment(QueueController.self) private var controller
    @Bindable var model: SearchModel

    private var soundcloud: Bool { model.shownSource == .soundcloud }
    private func showing(_ k: SearchShow) -> Bool { model.shown == .all || model.shown == k }

    var body: some View {
        VStack(spacing: 0) {
            if !model.isEmpty {
                FilterBar(options: kinds, selection: Binding(get: { model.shown }, set: { model.show = $0 }))
            }
            content
        }
        .opacity(model.stale ? 0.45 : 1)
        .allowsHitTesting(!model.stale)
        .transaction { $0.animation = nil }
    }

    /// Jump straight to one kind of result.
    private var kinds: [(value: SearchShow, title: String)] {
        var k: [(value: SearchShow, title: String)] = [(.all, "All")]
        if !model.songs.isEmpty { k.append((.songs, "\(soundcloud ? "Tracks" : "Songs") (\(model.songs.count))")) }
        if model.artistCount > 0 { k.append((.artists, "Artists (\(model.artistCount))")) }
        if !model.collections.isEmpty { k.append((.albums, "\(soundcloud ? "Sets" : "Albums") (\(model.collections.count))")) }
        return k
    }

    @ViewBuilder private var content: some View {
        if !model.links.isEmpty {
            ScrollView {
                VStack(spacing: 6) {
                    ForEach(model.links) { s in
                        LinkCard(staged: s) {
                            model.links.removeAll { $0.id == s.id }
                            if model.links.isEmpty { model.reset() }
                        }
                    }
                    Text("Press Return to add \(model.links.count == 1 ? "it" : "them") to the Queue.")
                        .font(.callout).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 4)
                }
                .padding(.horizontal, 16)
            }
        } else if let error = model.error {
            TopMessage("Search failed", symbol: "wifi.exclamationmark", text: error)
        } else if model.isEmpty {
            TopMessage(model.searching ? "Searching…" : (model.searched ? "No results" : "Search \(model.source.rawValue)"),
                       symbol: model.source == .soundcloud ? "cloud" : "music.note",
                       text: model.searched || model.searching ? "" : "Find a song, album, or artist.",
                       spotify: model.source == .spotify)
        } else {
            List {
                if !model.songs.isEmpty, showing(.songs) {
                    ListHeading(title: soundcloud ? "Tracks" : "Songs", first: true)
                    ForEach(model.songs, id: \.sourceURL) { song in
                        TrackRow(track: song, selected: model.selected.contains(song.sourceURL), match: model.matches[song.sourceURL] ?? .none,
                                 showAlbum: !soundcloud) { on in
                            if on { model.selected.insert(song.sourceURL) } else { model.selected.remove(song.sourceURL) }
                        } download: {
                            controller.enqueue([song])
                        }
                    }
                }
                if !model.collections.isEmpty, showing(.albums) {
                    ListHeading(title: soundcloud ? "Sets" : "Albums", first: model.shown == .albums || model.songs.isEmpty)
                    ForEach(model.collections) { c in NavigationLink(value: c) { CollectionRow(ref: c) } }
                }
                if model.artistCount > 0, showing(.artists) {
                    ListHeading(title: "Artists", first: model.shown == .artists || (model.songs.isEmpty && model.collections.isEmpty))
                    ForEach(model.people) { c in NavigationLink(value: c) { CollectionRow(ref: c) } }
                    ForEach(model.appleArtists) { artist in
                        NavigationLink(value: artist) {
                            HStack(spacing: 12) {
                                Image(systemName: "person.crop.circle.fill").font(.system(size: 36)).foregroundStyle(.tertiary).frame(width: 42, height: 42)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(artist.name).font(.body.weight(.medium))
                                    if let g = artist.genre { Text(g).font(.callout).foregroundStyle(.secondary) }
                                }
                            }
                            .padding(.vertical, 3)
                        }
                    }
                }
            }
            .listStyle(.inset)
            .contentMargins(.top, 0, for: .scrollContent)
        }
    }
}

struct SpotifyArtistDetail: View {
    let artist: CollectionRef
    @State private var result: SpotifySearch.Discography?
    @State private var error: String?

    var body: some View {
        VStack(spacing: 0) {
            if let r = result {
                if r.partial {
                    Label("Partial list: Spotify returned \(r.albums.count) of \(r.total) releases.", systemImage: "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(.orange)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(16)
                }
                if r.albums.isEmpty {
                    TopMessage("No albums found", symbol: "square.stack", text: "")
                } else {
                    List(r.albums) { a in NavigationLink(value: a) { CollectionRow(ref: a) } }.listStyle(.inset)
                }
            } else if let error {
                TopMessage("Couldn't load albums", symbol: "exclamationmark.triangle", text: error)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(artist.title)
        .task {
            guard result == nil else { return }
            do { result = try await SpotifySearch.albums(ofArtist: artist.id) } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
}

/// An empty or error state near the top of a page, not floating mid-window.
struct TopMessage: View {
    let title: String, symbol: String, text: String
    /// Draws Spotify's mark instead of the symbol.
    let spotify: Bool

    init(_ title: String, symbol: String, text: String, spotify: Bool = false) {
        self.title = title; self.symbol = symbol; self.text = text; self.spotify = spotify
    }

    var body: some View {
        VStack(spacing: 8) {
            // Symbols differ in height; a fixed box keeps the text in place.
            Group {
                if spotify {
                    SpotifyMark().foregroundStyle(.tertiary)
                } else {
                    Image(systemName: symbol).font(.system(size: 30)).foregroundStyle(.tertiary)
                }
            }
            .frame(height: 40)
            Text(title).font(.title3.weight(.semibold)).foregroundStyle(.secondary)
            if !text.isEmpty { Text(text).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 360) }
        }
        .padding(.horizontal, 16).padding(.top, 56)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

/// An Apple album, a SoundCloud set, or a SoundCloud artist's uploads.
struct CollectionDetail: View {
    @Environment(QueueController.self) private var controller
    let ref: CollectionRef
    private var isAlbum: Bool { ref.kind == .appleAlbum || ref.kind == .spotifyAlbum }
    @State private var tracks: [TrackMetadata] = []
    @State private var selected = Set<String>()
    @State private var matches: [String: LibraryMatch] = [:]
    @State private var loading = true
    @State private var error: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .bottom, spacing: 16) {
                ArtworkThumb(url: ref.artworkURL, size: 120)
                VStack(alignment: .leading, spacing: 4) {
                    Text(ref.title).font(.title2.weight(.semibold)).lineLimit(2)
                    Text(ref.subtitle).font(.title3).foregroundStyle(.secondary)
                    Text([ref.year, loading && ref.trackCount == 0 ? nil : "\(loading ? ref.trackCount : tracks.count) tracks"].compactMap { $0 }.joined(separator: " · "))
                        .font(.callout).foregroundStyle(.secondary)
                    ViewThatFits(in: .horizontal) {
                        HStack { actions }
                        VStack(alignment: .leading) { actions }
                    }
                    .padding(.top, 6)
                }
                Spacer()
            }
            .padding(16)
            if loading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error {
                TopMessage("Couldn't load tracks", symbol: "exclamationmark.triangle", text: error)
            } else {
                List {
                    ForEach(Array(tracks.enumerated()), id: \.element.sourceURL) { i, t in
                        TrackRow(track: t, selected: selected.contains(t.sourceURL), match: matches[t.sourceURL] ?? .none,
                                 showAlbum: false, number: isAlbum ? (t.trackNumber ?? i + 1) : nil) { on in
                            if on { selected.insert(t.sourceURL) } else { selected.remove(t.sourceURL) }
                        } download: {
                            controller.enqueue([t])
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
        .navigationTitle(ref.title)
        .task {
            guard tracks.isEmpty else { return }
            do {
                switch ref.kind {
                case .appleAlbum: tracks = try await AppleSearch.tracks(ofAlbum: Int(ref.id) ?? 0)
                case .spotifyAlbum: tracks = try await SpotifySearch.tracks(ofAlbum: ref)
                default: tracks = try await SoundCloudSearch.tracks(of: ref)
                }
                loading = false
                for t in tracks {
                    matches[t.sourceURL] = await controller.libraryMatch(t)
                }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription; loading = false }
            }
        }
    }

    private var missing: Int { tracks.filter { matches[$0.sourceURL] != .inLibrary }.count }
    private var checked: Bool { matches.count >= tracks.count }

    @ViewBuilder private var actions: some View {
        Button {
            Task { await controller.enqueueMissing(tracks, collection: ref) }
        } label: {
            // Plain HStack: Label's icon sits too close to the text in this style.
            HStack(spacing: 4) {
                Image(systemName: "arrow.down.circle.fill")
                Text("Download All")
            }
            .padding(.leading, -3)
        }
        .buttonStyle(.borderedProminent)
        .disabled(tracks.isEmpty || !checked || missing == 0)
        .help(missing == 0 && checked ? "Every track is already in your library" : "Tracks you already have are skipped but stay in the playlist")
        Button {
            controller.enqueue(tracks.filter { selected.contains($0.sourceURL) }, collection: ref, total: tracks.count)
            selected = []
        } label: { Text("Download \(selected.count) Selected") }
            .disabled(selected.isEmpty)
    }
}

struct ArtistDetail: View {
    let artist: AppleSearch.Artist
    @State private var albums: [CollectionRef] = []
    @State private var loading = true

    var body: some View {
        Group {
            if loading {
                ProgressView()
            } else if albums.isEmpty {
                TopMessage("No albums found", symbol: "square.stack", text: "")
            } else {
                List(albums) { a in NavigationLink(value: a) { CollectionRow(ref: a) } }
                    .listStyle(.inset)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle(artist.name)
        .task {
            albums = ((try? await AppleSearch.albums(ofArtist: artist.id)) ?? []).map(AppleSearch.ref)
            loading = false
        }
    }
}

struct CollectionRow: View {
    let ref: CollectionRef
    var body: some View {
        HStack(spacing: 12) {
            ArtworkThumb(url: ref.artworkURL, size: 42)
                .clipShape(ref.kind == .soundcloudUser || ref.kind == .spotifyArtist ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: 6)))
            VStack(alignment: .leading, spacing: 2) {
                Text(ref.title).font(.body.weight(.medium)).lineLimit(1)
                let detail = [ref.subtitle, ref.year, ref.trackCount > 0 ? "\(ref.trackCount) tracks" : nil].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                // No empty second line: it pushes a lone name off center.
                if !detail.isEmpty { Text(detail).font(.callout).foregroundStyle(.secondary).lineLimit(1) }
            }
        }
        .padding(.vertical, 3)
    }
}

struct TrackRow: View {
    let track: TrackMetadata
    let selected: Bool
    let match: LibraryMatch
    var showAlbum = true
    var number: Int? = nil
    let toggle: (Bool) -> Void
    let download: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Toggle("", isOn: Binding(get: { selected }, set: toggle))
                .toggleStyle(.checkbox)
                .labelsHidden()
                .fixedSize()
                // Sits closer to the track number or artwork than the row's other gaps.
                .padding(.trailing, -4)
            if let number {
                Text("\(number)").monospacedDigit().foregroundStyle(.secondary).frame(minWidth: 18, alignment: .leading)
                    .padding(.trailing, -4)
            } else {
                ArtworkThumb(url: thumb(track.artworkURL), size: 36)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(track.taggedTitle).font(.body.weight(.medium)).lineLimit(1)
                Text(([track.displayArtist] + (showAlbum ? [track.album].compactMap { $0 } : [])).joined(separator: " · "))
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            switch match {
            case .inLibrary: Pill(text: "In library", symbol: "checkmark", tint: .green)
            case .possible: Pill(text: "Possible match", symbol: "questionmark", tint: .orange)
            case .none: EmptyView()
            }
            if let d = track.duration {
                Text(String(format: "%d:%02d", Int(d) / 60, Int(d) % 60)).monospacedDigit().foregroundStyle(.secondary)
            }
            Button(action: download) { Image(systemName: "arrow.down.circle").font(.title3) }
                .buttonStyle(.borderless)
                .help(match == .inLibrary ? "Already in your library; Crate will skip it" : match == .possible ? "Same name as a file you have, but the length differs or is unknown. Crate will ask." : "Download")
        }
        .padding(.vertical, 2)
        // Row lines run the full width instead of starting at the title.
        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
    }

    private func thumb(_ url: URL?) -> URL? {
        url.flatMap { URL(string: $0.absoluteString.replacingOccurrences(of: "3000x3000bb", with: "200x200bb").replacingOccurrences(of: "ab67616d0000b273", with: "ab67616d00001e02")) }
    }
}
