import SwiftUI
import CrateCore

enum SearchSource: String, CaseIterable, Identifiable {
    case apple = "Apple Music", soundcloud = "SoundCloud"
    var id: String { rawValue }
}

/// Search Apple's catalog or SoundCloud and download through the normal pipeline.
struct SearchScreen: View {
    @Environment(QueueController.self) private var controller
    @AppStorage("searchSource") private var source: SearchSource = .apple
    @State private var term = ""
    @State private var songs: [TrackMetadata] = []
    @State private var collections: [CollectionRef] = []
    @State private var people: [CollectionRef] = []
    @State private var appleArtists: [AppleSearch.Artist] = []
    @State private var searching = false
    @State private var error: String?
    @State private var searchTask: Task<Void, Never>?
    @State private var selectedSongs = Set<String>()
    @State private var inLibrary: [String: Bool] = [:]
    @State private var path = NavigationPath()

    private var isEmpty: Bool { songs.isEmpty && collections.isEmpty && people.isEmpty && appleArtists.isEmpty }

    var body: some View {
        NavigationStack(path: $path) {
            VStack(spacing: 0) {
                searchField.padding(16)
                Divider()
                content
            }
            .navigationTitle("Search")
            .navigationDestination(for: CollectionRef.self) { CollectionDetail(ref: $0) }
            .navigationDestination(for: AppleSearch.Artist.self) { ArtistDetail(artist: $0) }
            .toolbar {
                // Source switch in the toolbar, like the Music app's scope control.
                ToolbarItem(placement: .principal) {
                    Picker("Search in", selection: $source) {
                        ForEach(SearchSource.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
                ToolbarItem(placement: .primaryAction) {
                    if !selectedSongs.isEmpty {
                        Button {
                            controller.enqueue(songs.filter { selectedSongs.contains($0.sourceURL) })
                            selectedSongs = []
                        } label: {
                            Label("Download \(selectedSongs.count) Selected", systemImage: "arrow.down.circle")
                        }
                    }
                }
            }
            .onChange(of: source) { _, _ in clear(); run(immediately: true) }
        }
    }

    private var searchField: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.title3).foregroundStyle(.secondary)
                TextField(source == .apple ? "Songs, artists, albums" : "Tracks, sets, artists on SoundCloud", text: $term)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .onSubmit { run(immediately: true) }
                    .onChange(of: term) { _, _ in run(immediately: false) }
                if searching { ProgressView().controlSize(.small) }
                if !term.isEmpty {
                    Button { term = ""; clear() } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                }
            }
        }
        .padding(14)
        .glassPanel(cornerRadius: 18)
    }

    @ViewBuilder private var content: some View {
        if let error {
            ContentUnavailableView("Search failed", systemImage: "wifi.exclamationmark", description: Text(error))
                .frame(maxHeight: .infinity)
        } else if isEmpty {
            ContentUnavailableView(term.isEmpty ? "Search \(source.rawValue)" : (searching ? "Searching…" : "No results"),
                                   systemImage: source == .apple ? "music.note" : "cloud",
                                   description: Text(term.isEmpty ? "Find a song, album, or artist, then download it the same way as a pasted link." : ""))
                .frame(maxHeight: .infinity)
        } else {
            List {
                if !songs.isEmpty {
                    Section(source == .apple ? "Songs" : "Tracks") {
                        ForEach(songs, id: \.sourceURL) { song in
                            TrackRow(track: song, selected: selectedSongs.contains(song.sourceURL), inLibrary: inLibrary[song.sourceURL],
                                     showAlbum: source == .apple) { on in
                                if on { selectedSongs.insert(song.sourceURL) } else { selectedSongs.remove(song.sourceURL) }
                            } download: {
                                controller.enqueue([song])
                            }
                        }
                    }
                }
                if !collections.isEmpty {
                    Section(source == .apple ? "Albums" : "Sets") {
                        ForEach(collections) { c in NavigationLink(value: c) { CollectionRow(ref: c) } }
                    }
                }
                if !people.isEmpty {
                    Section("Artists") {
                        ForEach(people) { c in NavigationLink(value: c) { CollectionRow(ref: c) } }
                    }
                }
                if !appleArtists.isEmpty {
                    Section("Artists") {
                        ForEach(appleArtists) { artist in
                            NavigationLink(value: artist) {
                                Label {
                                    VStack(alignment: .leading) {
                                        Text(artist.name).font(.body.weight(.medium))
                                        if let g = artist.genre { Text(g).font(.callout).foregroundStyle(.secondary) }
                                    }
                                } icon: { Image(systemName: "person.crop.circle").font(.title2) }
                            }
                        }
                    }
                }
            }
            .listStyle(.inset)
        }
    }

    private func clear() {
        songs = []; collections = []; people = []; appleArtists = []; selectedSongs = []; error = nil
    }

    private func run(immediately: Bool) {
        searchTask?.cancel()
        let q = term
        let src = source
        searchTask = Task {
            if !immediately { try? await Task.sleep(for: .milliseconds(src == .apple ? 450 : 700)) }
            guard !Task.isCancelled, !q.trimmingCharacters(in: .whitespaces).isEmpty else { return }
            searching = true
            defer { searching = false }
            do {
                switch src {
                case .apple:
                    let r = try await AppleSearch.search(q)
                    guard !Task.isCancelled else { return }
                    clear()
                    songs = r.songs; collections = r.albums.map(AppleSearch.ref); appleArtists = r.artists
                case .soundcloud:
                    let r = try await SoundCloudSearch.search(q)
                    guard !Task.isCancelled else { return }
                    clear()
                    songs = r.tracks; collections = r.sets; people = r.users
                }
                var status: [String: Bool] = [:]
                for s in songs {
                    if case .unique = await controller.libraryStatus(s) { status[s.sourceURL] = false } else { status[s.sourceURL] = true }
                }
                inLibrary = status
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}

/// An Apple album, a SoundCloud set, or a SoundCloud artist's uploads.
struct CollectionDetail: View {
    @Environment(QueueController.self) private var controller
    let ref: CollectionRef
    @State private var tracks: [TrackMetadata] = []
    @State private var selected = Set<String>()
    @State private var inLibrary: [String: Bool] = [:]
    @State private var loading = true
    @State private var error: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .bottom, spacing: 16) {
                ArtworkThumb(url: ref.artworkURL, size: 120)
                VStack(alignment: .leading, spacing: 4) {
                    Text(ref.title).font(.title2.weight(.semibold)).lineLimit(2)
                    Text(ref.subtitle).font(.title3).foregroundStyle(.secondary)
                    Text([ref.year, "\(loading ? ref.trackCount : tracks.count) tracks"].compactMap { $0 }.joined(separator: " · "))
                        .font(.callout).foregroundStyle(.secondary)
                    HStack {
                        Button {
                            controller.enqueue(tracks, collection: ref)
                        } label: { Label(ref.kind == .appleAlbum ? "Download Album" : "Download All", systemImage: "arrow.down.circle.fill") }
                            .buttonStyle(.borderedProminent)
                            .disabled(tracks.isEmpty)
                        Button {
                            controller.enqueue(tracks.filter { selected.contains($0.sourceURL) }, collection: ref)
                            selected = []
                        } label: { Text("Download \(selected.count) Selected") }
                            .disabled(selected.isEmpty)
                        Menu("Select") {
                            Button("All") { selected = Set(tracks.map(\.sourceURL)) }
                            Button("Not in Library") { selected = Set(tracks.filter { inLibrary[$0.sourceURL] != true }.map(\.sourceURL)) }
                            Button("None") { selected = [] }
                        }
                        .fixedSize()
                    }
                    .padding(.top, 6)
                }
                Spacer()
            }
            .padding(20)
            Divider()
            if loading {
                ProgressView().frame(maxHeight: .infinity)
            } else if let error {
                ContentUnavailableView("Couldn't load tracks", systemImage: "exclamationmark.triangle", description: Text(error))
            } else {
                List {
                    ForEach(Array(tracks.enumerated()), id: \.element.sourceURL) { i, t in
                        TrackRow(track: t, selected: selected.contains(t.sourceURL), inLibrary: inLibrary[t.sourceURL],
                                 showAlbum: false, number: ref.kind == .appleAlbum ? (t.trackNumber ?? i + 1) : nil) { on in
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
            do {
                tracks = ref.kind == .appleAlbum
                    ? try await AppleSearch.tracks(ofAlbum: Int(ref.id) ?? 0)
                    : try await SoundCloudSearch.tracks(of: ref)
                loading = false
                for t in tracks {
                    if case .unique = await controller.libraryStatus(t) { inLibrary[t.sourceURL] = false } else { inLibrary[t.sourceURL] = true }
                }
            } catch {
                self.error = error.localizedDescription
                loading = false
            }
        }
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
                ContentUnavailableView("No albums found", systemImage: "square.stack")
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
                .clipShape(ref.kind == .soundcloudUser ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: 6)))
            VStack(alignment: .leading, spacing: 2) {
                Text(ref.title).font(.body.weight(.medium)).lineLimit(1)
                Text([ref.subtitle, ref.year, ref.trackCount > 0 ? "\(ref.trackCount) tracks" : nil].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(.vertical, 3)
    }
}

struct TrackRow: View {
    let track: TrackMetadata
    let selected: Bool
    let inLibrary: Bool?
    var showAlbum = true
    var number: Int? = nil
    let toggle: (Bool) -> Void
    let download: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Toggle("", isOn: Binding(get: { selected }, set: toggle))
                .toggleStyle(.checkbox)
                .labelsHidden()
            if let number {
                Text("\(number)").monospacedDigit().foregroundStyle(.secondary).frame(width: 24, alignment: .trailing)
            } else {
                ArtworkThumb(url: thumb(track.artworkURL), size: 36)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(track.taggedTitle).font(.body.weight(.medium)).lineLimit(1)
                Text(([track.displayArtist] + (showAlbum ? [track.album].compactMap { $0 } : [])).joined(separator: " · "))
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if inLibrary == true { Pill(text: "In library", symbol: "checkmark", tint: .green) }
            if let d = track.duration {
                Text(String(format: "%d:%02d", Int(d) / 60, Int(d) % 60)).monospacedDigit().foregroundStyle(.secondary)
            }
            Button(action: download) { Image(systemName: "arrow.down.circle").font(.title3) }
                .buttonStyle(.borderless)
                .help(inLibrary == true ? "Already in your library; Crate will skip it" : "Download")
        }
        .padding(.vertical, 2)
    }

    private func thumb(_ url: URL?) -> URL? {
        url.flatMap { URL(string: $0.absoluteString.replacingOccurrences(of: "3000x3000bb", with: "200x200bb")) }
    }
}
