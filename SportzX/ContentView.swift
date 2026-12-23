import SwiftUI
import StreamKit

struct ContentView: View {
    @State private var tab = Self.initialTab

    var body: some View {
        #if DEBUG
        if UserDefaults.standard.string(forKey: "demoScreen") == "detail" {
            NavigationStack { ChannelDetailView(channel: AppModel.demoChannels[0]) }
        } else { tabs }
        #else
        tabs
        #endif
    }

    private static var initialTab: String {
        #if DEBUG
        return UserDefaults.standard.string(forKey: "demoScreen") ?? "home"
        #else
        return "home"
        #endif
    }

    private var tabs: some View {
        TabView(selection: $tab) {
            HomeView()
                .tabItem { Label("Home", systemImage: "house.fill") }.tag("home")
            LiveView()
                .tabItem { Label("Live", systemImage: "dot.radiowaves.left.and.right") }.tag("live")
            CategoriesView()
                .tabItem { Label("Categories", systemImage: "square.grid.2x2.fill") }.tag("categories")
            FavoritesView()
                .tabItem { Label("Favorites", systemImage: "star.fill") }.tag("favorites")
            SourcesView()
                .tabItem { Label("Sources", systemImage: "antenna.radiowaves.left.and.right") }.tag("sources")
            DiscoveryView()
                .tabItem { Label("Discover", systemImage: "globe.americas.fill") }.tag("discover")
        }
        .tint(Theme.brand)
    }
}

// MARK: - Shared channel views

struct AvailabilityDot: View {
    let status: AvailabilityStatus
    var color: Color {
        switch status {
        case .available: return .green
        case .unavailable: return .red
        case .expired: return .orange
        case .unknown: return .gray
        }
    }
    var body: some View { Circle().fill(color).frame(width: 8, height: 8) }
}

struct ChannelCard: View {
    let channel: DiscoveredChannel
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 12).fill(Theme.card)
                    .aspectRatio(16/9, contentMode: .fit)
                Image(systemName: "sportscourt.fill")
                    .font(.largeTitle).foregroundStyle(Theme.brand.opacity(0.75))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                HStack(spacing: 5) {
                    AvailabilityDot(status: channel.availability)
                    Text(channel.protoLabel).font(.caption2.bold())
                }
                .padding(6)
                .background(.black.opacity(0.35), in: Capsule())
                .padding(8)
            }
            Text(channel.name).font(.subheadline.bold()).lineLimit(1)
            Text(channel.category ?? "Uncategorized").font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct ChannelRow: View {
    let channel: DiscoveredChannel
    @EnvironmentObject var model: AppModel
    var body: some View {
        HStack(spacing: 12) {
            AvailabilityDot(status: channel.availability)
            VStack(alignment: .leading) {
                Text(channel.name).font(.headline)
                Text("\(channel.category ?? "Uncategorized") · \(channel.protoLabel)")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button { model.toggleFavorite(channel) } label: {
                Image(systemName: model.isFavorite(channel) ? "star.fill" : "star")
                    .foregroundStyle(model.isFavorite(channel) ? Theme.brand : .secondary)
            }
            .buttonStyle(.plain)
        }
    }
}

struct EmptyStateHint: View {
    var body: some View {
        ContentUnavailableView {
            Label("No channels yet", systemImage: "antenna.radiowaves.left.and.right")
        } description: {
            Text("Add a playlist URL or enable a public directory in the Sources tab.")
        }
    }
}
