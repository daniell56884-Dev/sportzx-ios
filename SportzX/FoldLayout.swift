import SwiftUI
import StreamKit

extension GeometryProxy {
    /// Where the iPhone Duo fold crosses this view, or nil on other devices, on the
    /// outer display, and before iOS 27.1. Includes the fold while the device is flat.
    var foldFrame: CGRect? {
        #if compiler(>=6.4)   // Xcode 27; older SDKs do not have this API
        if #available(iOS 27.1, *) {
            return reservedRegions(kind: .division, options: [.includeInactive]).first?.frame
        }
        #endif
        return nil
    }

    /// The fold, only when it splits this view into left and right halves.
    var verticalFold: CGRect? {
        guard let fold = foldFrame, fold.height > fold.width,
              fold.minX > 0, fold.maxX < size.width else { return nil }
        return fold
    }
}

/// Channel cards that fill the available width. When a vertical fold crosses the
/// grid, the columns split evenly around it so that no card sits on the crease.
struct ChannelGrid: View {
    let channels: [DiscoveredChannel]
    let width: CGFloat
    let fold: CGRect?

    private let spacing: CGFloat = 16
    private let minimumCard: CGFloat = 160

    var body: some View {
        if let fold {
            let left = fold.minX
            let right = width - fold.maxX
            let perSide = max(Int((min(left, right) - spacing) / (minimumCard + spacing)), 1)
            HStack(alignment: .top, spacing: 0) {
                half(perSide, first: true).padding(.leading, spacing).frame(width: left)
                Color.clear.frame(width: fold.width, height: 1)
                half(perSide, first: false).padding(.trailing, spacing).frame(width: right)
            }
            .padding(.vertical, spacing)
        } else {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: minimumCard), spacing: spacing)],
                      spacing: spacing) { cards(channels) }
                .padding(spacing)
        }
    }

    private func half(_ perSide: Int, first: Bool) -> some View {
        let mine = channels.enumerated()
            .filter { ($0.offset % (perSide * 2) < perSide) == first }
            .map(\.element)
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: spacing), count: perSide),
                         spacing: spacing) { cards(mine) }
    }

    private func cards(_ items: [DiscoveredChannel]) -> some View {
        ForEach(items) { channel in
            NavigationLink(value: channel) { ChannelCard(channel: channel) }.buttonStyle(.plain)
        }
    }
}

/// Rows on narrow screens; a fold-aware card grid when there is room for one.
struct ChannelCollection: View {
    let channels: [DiscoveredChannel]
    @Environment(\.horizontalSizeClass) private var hSize

    var body: some View {
        if hSize == .regular {
            GeometryReader { proxy in
                ScrollView {
                    ChannelGrid(channels: channels, width: proxy.size.width, fold: proxy.verticalFold)
                }
            }
        } else {
            List(channels) { channel in
                NavigationLink(value: channel) { ChannelRow(channel: channel) }
            }
            .scrollContentBackground(.hidden)
        }
    }
}
