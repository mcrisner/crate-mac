import SwiftUI
import CrateCore

/// Search Apple's catalog and download through the normal pipeline.
struct SearchScreen: View {
    @Environment(QueueController.self) private var controller
    @State private var term = ""
    @State private var results = AppleSearch.Results()
    @State private var searching = false
    @State private var error: String?
    @State private var searchTask: Task<Void, Never>?
    @State private var selectedSongs = Set<String>()
    @State private var inLibrary: [String: Bool] = [:]
    @State private var path = NavigationPath()

    var body: some View {
        NavigationStack(path: $path) {
            VStack(spacing: 0) {
                searchField.padding(16)
                Divider()
                content
            }
            .navigationTitle("Search")
            .navigationDestination(for: AppleSearch.Album.self) { AlbumDetail(album: $0) }
            .navigationDestination(for: AppleSearch.Artist.self) { ArtistDetail(artist: $0) }
            .toolbar {
                if !selectedSongs.isEmpty {
                    Button {
                        controller.enqueue(results.songs.filter { selectedSongs.contains($0.sourceURL) })
                        selectedSongs = []
                    } label: {
                        Label("Download \(selectedSongs.count) Selected", systemImage: "arrow.down.circle")
                    }
                }
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").font(.title3).foregroundStyle(.secondary)
            TextField("Songs, artists, albums", text: $term)
                .textFieldStyle(.plain)
                .font(.title3)
                .onSubmit { run(immediately: true) }
                .onChange(of: term) { _, _ in run(immediately: false) }
            if searching { ProgressView().controlSize(.small) }
            if !term.isEmpty {
                Button { term = ""; results = .init(); selectedSongs = [] } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .glassPanel(cornerRadius: 18)
    }

    @ViewBuilder private var content: some View {
        if let error {
            ContentUnavailableView("Search failed", systemImage: "wifi.exclamationmark", description: Text(error))
                .frame(maxHeight: .infinity)
        } else if results.isEmpty {
            ContentUnavailableView(term.isEmpty ? "Search Apple's catalog" : "No results",
                                   systemImage: "magnifyingglass",
                                   description: Text(term.isEmpty ? "Find a song, album, or artist, then download it the same way as a pasted link." : "Try a different spelling."))
                .frame(maxHeight: .infinity)
        } else {
            List {
                if !results.songs.isEmpty {
                    Section("Songs") {
                        ForEach(results.songs, id: \.sourceURL) { song in
                            TrackRow(track: song, selected: selectedSongs.contains(song.sourceURL), inLibrary: inLibrary[song.sourceURL],
                                     showAlbum: true) { on in
                                if on { selectedSongs.insert(song.sourceURL) } else { selectedSongs.remove(song.sourceURL) }
                            } download: {
                                controller.enqueue([song])
                            }
                        }
                    }
                }
                if !results.albums.isEmpty {
                    Section("Albums") {
                        ForEach(results.albums) { album in
                            NavigationLink(value: album) { AlbumRow(album: album) }
                        }
                    }
                }
                if !results.artists.isEmpty {
                    Section("Artists") {
                        ForEach(results.artists) { artist in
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

    private func run(immediately: Bool) {
        searchTask?.cancel()
        let q = term
        searchTask = Task {
            if !immediately { try? await Task.sleep(for: .milliseconds(450)) }
            guard !Task.isCancelled, !q.trimmingCharacters(in: .whitespaces).isEmpty else { return }
            searching = true
            defer { searching = false }
            do {
                let r = try await AppleSearch.search(q)
                guard !Task.isCancelled else { return }
                results = r
                error = nil
                selectedSongs = []
                var status: [String: Bool] = [:]
                for s in r.songs {
                    if case .unique = await controller.libraryStatus(s) { status[s.sourceURL] = false } else { status[s.sourceURL] = true }
                }
                inLibrary = status
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}

struct AlbumDetail: View {
    @Environment(QueueController.self) private var controller
    let album: AppleSearch.Album
    @State private var tracks: [TrackMetadata] = []
    @State private var selected = Set<String>()
    @State private var inLibrary: [String: Bool] = [:]
    @State private var loading = true
    @State private var error: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .bottom, spacing: 16) {
                ArtworkThumb(url: album.artworkURL, size: 120)
                VStack(alignment: .leading, spacing: 4) {
                    Text(album.title).font(.title2.weight(.semibold)).lineLimit(2)
                    Text(album.artist).font(.title3).foregroundStyle(.secondary)
                    Text([album.year, "\(album.trackCount) tracks"].compactMap { $0 }.joined(separator: " · "))
                        .font(.callout).foregroundStyle(.secondary)
                    HStack {
                        Button {
                            controller.enqueue(tracks, album: album)
                        } label: { Label("Download Album", systemImage: "arrow.down.circle.fill") }
                            .buttonStyle(.borderedProminent)
                            .disabled(tracks.isEmpty)
                        Button {
                            controller.enqueue(tracks.filter { selected.contains($0.sourceURL) }, album: album)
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
                    ForEach(tracks, id: \.sourceURL) { t in
                        TrackRow(track: t, selected: selected.contains(t.sourceURL), inLibrary: inLibrary[t.sourceURL],
                                 showAlbum: false, number: t.trackNumber) { on in
                            if on { selected.insert(t.sourceURL) } else { selected.remove(t.sourceURL) }
                        } download: {
                            controller.enqueue([t])
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
        .navigationTitle(album.title)
        .task {
            do {
                tracks = try await AppleSearch.tracks(ofAlbum: album.id)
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
    @State private var albums: [AppleSearch.Album] = []
    @State private var loading = true

    var body: some View {
        Group {
            if loading {
                ProgressView()
            } else if albums.isEmpty {
                ContentUnavailableView("No albums found", systemImage: "square.stack")
            } else {
                List(albums) { a in NavigationLink(value: a) { AlbumRow(album: a) } }
                    .listStyle(.inset)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle(artist.name)
        .task {
            albums = (try? await AppleSearch.albums(ofArtist: artist.id)) ?? []
            loading = false
        }
    }
}

struct AlbumRow: View {
    let album: AppleSearch.Album
    var body: some View {
        HStack(spacing: 12) {
            ArtworkThumb(url: album.artworkURL, size: 42)
            VStack(alignment: .leading, spacing: 2) {
                Text(album.title).font(.body.weight(.medium)).lineLimit(1)
                Text([album.artist, album.year, "\(album.trackCount) tracks"].compactMap { $0 }.joined(separator: " · "))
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
