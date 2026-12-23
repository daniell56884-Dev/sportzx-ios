import SwiftUI
import StreamKit

// MARK: - Home

struct HomeView: View {
    @EnvironmentObject var model: AppModel
    @State private var query = ""
    @State private var selectedCategory: String? = nil

    private var results: [DiscoveredChannel] {
        var list = model.search(query)
        if let c = selectedCategory { list = list.filter { $0.category == c } }
        return list
    }


    var body: some View {
        NavigationStack {
            GeometryReader { proxy in
            ScrollView {
                if model.isEmpty {
                    EmptyStateHint().padding(.top, 60)
                } else {
                    if !model.recentChannels.isEmpty && query.isEmpty {
                        SectionHeader("Recently watched")
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 12) {
                                ForEach(model.recentChannels) { ch in
                                    NavigationLink(value: ch) { ChannelCard(channel: ch).frame(width: 220) }
                                        .buttonStyle(.plain)
                                }
                            }.padding(.horizontal)
                        }
                    }
                    if !model.categories.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                Chip(title: "All", selected: selectedCategory == nil) { selectedCategory = nil }
                                ForEach(model.categories, id: \.self) { cat in
                                    Chip(title: cat, selected: selectedCategory == cat) {
                                        selectedCategory = (selectedCategory == cat) ? nil : cat
                                    }
                                }
                            }.padding(.horizontal)
                        }.padding(.top, 8)
                    }
                    ChannelGrid(channels: results, width: proxy.size.width, fold: proxy.verticalFold)
                }
            }
            }
            .brandBackground()
            .navigationTitle("SportzX")
            .searchable(text: $query, prompt: "Search channels or sports")
            .navigationDestination(for: DiscoveredChannel.self) { ChannelDetailView(channel: $0) }
            .refreshable { await model.refresh() }
            .overlay { if model.loading && model.isEmpty { ProgressView() } }
        }
    }
}

// MARK: - Live

struct LiveView: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        NavigationStack {
            ChannelCollection(channels: model.channels)
            .brandBackground()
            .navigationTitle("Live TV")
            .navigationDestination(for: DiscoveredChannel.self) { ChannelDetailView(channel: $0) }
            .overlay { if model.isEmpty { EmptyStateHint() } }
            .refreshable { await model.refresh() }
        }
    }
}

// MARK: - Categories

struct CategoriesView: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        NavigationStack {
            List(model.categories, id: \.self) { cat in
                NavigationLink { CategoryChannelsView(category: cat) } label: {
                    HStack {
                        Image(systemName: "sportscourt").foregroundStyle(Theme.brand)
                        Text(cat)
                        Spacer()
                        Text("\(model.channels(in: cat).count)").foregroundStyle(.secondary)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .brandBackground()
            .navigationTitle("Categories")
            .overlay { if model.categories.isEmpty { EmptyStateHint() } }
        }
    }
}

struct CategoryChannelsView: View {
    let category: String
    @EnvironmentObject var model: AppModel
    var body: some View {
        ChannelCollection(channels: model.channels(in: category))
        .brandBackground()
        .navigationTitle(category)
        .navigationDestination(for: DiscoveredChannel.self) { ChannelDetailView(channel: $0) }
    }
}

// MARK: - Favorites

struct FavoritesView: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        NavigationStack {
            ChannelCollection(channels: model.favoriteChannels)
            .brandBackground()
            .navigationTitle("Favorites")
            .navigationDestination(for: DiscoveredChannel.self) { ChannelDetailView(channel: $0) }
            .overlay {
                if model.favoriteChannels.isEmpty {
                    ContentUnavailableView("No favorites yet", systemImage: "star",
                                           description: Text("Tap the star on any channel to save it here."))
                }
            }
        }
    }
}

// MARK: - Sources (management + add + registry)

struct SourcesView: View {
    @EnvironmentObject var model: AppModel
    @State private var newURL = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Add a source") {
                    TextField("https://example.com/playlist.m3u8", text: $newURL)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .keyboardType(.URL)
                    Button("Add & verify") {
                        let u = newURL; newURL = ""
                        Task { await model.addSource(u) }
                    }
                    .disabled(newURL.isEmpty)
                    Text("Add only playlists you own or are authorized to use.")
                        .font(.caption).foregroundStyle(.secondary)
                    if let err = model.lastError {
                        Text(err).font(.caption).foregroundStyle(.red)
                    }
                }

                Section("Find more") {
                    NavigationLink { DiscoveryView() } label: {
                        Label("Discover sites on the web", systemImage: "globe.americas.fill")
                    }
                }

                Section("Public directories (opt-in)") {
                    ForEach(model.registry.entries) { entry in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(entry.name).font(.subheadline.bold())
                            Text(entry.note).font(.caption).foregroundStyle(.secondary)
                            Button("Enable & import") { Task { await model.enableRegistry(entry.id) } }
                                .font(.caption).buttonStyle(.bordered).tint(Theme.brand)
                        }
                    }
                }

                Section("Your sources") {
                    if model.sources.isEmpty {
                        Text("No sources yet.").foregroundStyle(.secondary)
                    }
                    ForEach(model.sources) { src in
                        SourceRow(source: src)
                    }
                }

                Section {
                    Button { Task { await model.refresh() } } label: {
                        Label(model.loading ? "Refreshing…" : "Refresh all sources", systemImage: "arrow.clockwise")
                    }.disabled(model.loading)
                }

                Section("About") {
                    LabeledContent("App", value: "SportzX")
                    LabeledContent("Bundle", value: "com.sportzx.live")
                    LabeledContent("Channels", value: "\(model.channels.count)")
                }
            }
            .scrollContentBackground(.hidden)
            .brandBackground()
            .navigationTitle("Sources")
        }
    }
}

struct SourceRow: View {
    let source: Source
    @EnvironmentObject var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                AvailabilityDot(status: source.availability)
                Text(source.name).font(.subheadline.bold()).lineLimit(1)
                Spacer()
                Toggle("", isOn: Binding(
                    get: { source.enabled },
                    set: { v in Task { await model.setSourceEnabled(v, source.id) } }
                )).labelsHidden().tint(Theme.brand)
            }
            Text("\(source.domain) · \(source.type.rawValue) · \(source.channelCount) channels")
                .font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 10) {
                Text("Confidence \(Int(source.confidence * 100))%")
                if let d = source.lastVerified {
                    Text("Verified \(d.formatted(.relative(presentation: .numeric)))")
                }
            }.font(.caption2).foregroundStyle(.tertiary)
            if let err = source.errorHistory.last {
                Text("Last error: \(err.message)").font(.caption2).foregroundStyle(.red).lineLimit(1)
            }
            Button(role: .destructive) { Task { await model.removeSource(source.id) } } label: {
                Text("Remove").font(.caption)
            }
        }
    }
}

// MARK: - Channel detail

struct ChannelDetailView: View {
    let channel: DiscoveredChannel
    @EnvironmentObject var model: AppModel
    @State private var playing = false

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                if let fold = proxy.verticalFold {
                    // Open iPhone Duo: artwork on one side of the fold, details on the other.
                    HStack(alignment: .top, spacing: 0) {
                        artwork.padding(.leading).frame(width: fold.minX)
                        Color.clear.frame(width: fold.width, height: 1)
                        details.padding(.trailing).frame(width: proxy.size.width - fold.maxX)
                    }
                    .padding(.vertical)
                } else if proxy.size.width >= 700 {
                    HStack(alignment: .top, spacing: 24) { artwork; details }.padding()
                } else {
                    VStack(spacing: 16) { artwork; details }.padding()
                }
            }
        }
        .brandBackground()
        .navigationTitle(channel.name)
        .navigationBarTitleDisplayMode(.inline)
        .fullScreenCover(isPresented: $playing) {
            if let url = channel.primaryStreamURL { PlayerView(title: channel.name, url: url) }
        }
    }

    private var artwork: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 16).fill(Theme.card).aspectRatio(16/9, contentMode: .fit)
            Image(systemName: "sportscourt.fill").font(.system(size: 54)).foregroundStyle(Theme.brand.opacity(0.75))
        }
    }

    private var details: some View {
        VStack(spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(channel.name).font(.title2.bold())
                    Text(channel.category ?? "Uncategorized").foregroundStyle(.secondary)
                }
                Spacer()
                VStack(alignment: .trailing) {
                    HStack(spacing: 6) { AvailabilityDot(status: channel.availability); Text(channel.availabilityLabel) }
                    Text(channel.protoLabel).foregroundStyle(.secondary)
                }.font(.caption)
            }

            Button {
                model.markWatched(channel); playing = true
            } label: {
                Label(channel.primaryStreamURL == nil ? "No stream available" : "Play", systemImage: "play.fill")
                    .frame(maxWidth: .infinity).padding()
                    .background(Theme.brand, in: RoundedRectangle(cornerRadius: 12))
                    .foregroundStyle(.black)
            }
            .disabled(channel.primaryStreamURL == nil)

            Button { model.toggleFavorite(channel) } label: {
                Label(model.isFavorite(channel) ? "Remove from Favorites" : "Add to Favorites",
                      systemImage: model.isFavorite(channel) ? "star.slash" : "star")
                    .frame(maxWidth: .infinity).padding()
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
            }.tint(Theme.brand)

            if channel.streams.count > 1 {
                SectionHeader("Streams (\(channel.streams.count))")
                ForEach(channel.streams) { s in
                    HStack {
                        AvailabilityDot(status: s.availability)
                        Text(s.url.host ?? s.url.absoluteString).font(.caption).lineLimit(1)
                        Spacer()
                        Text(s.proto.rawValue.uppercased()).font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

// MARK: - Small components

struct SectionHeader: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.headline)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal).padding(.top, 8)
    }
}

struct Chip: View {
    let title: String
    let selected: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title).font(.subheadline.weight(.medium))
                .padding(.horizontal, 14).padding(.vertical, 7)
                .background(selected ? Theme.brand : Theme.card, in: Capsule())
                .foregroundStyle(selected ? .black : .primary)
        }.buttonStyle(.plain)
    }
}
