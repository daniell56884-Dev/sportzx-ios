import SwiftUI
import AVKit

/// Full-screen native player (AVPlayerViewController) with system controls,
/// Picture-in-Picture, AirPlay and fullscreen. Takes a title + stream URL.
///
/// AVPlayer natively handles HLS (.m3u8) and progressive MP4. MPEG-DASH is NOT
/// supported by AVPlayer — a DASH URL will fail here and needs a licensed
/// DASH-capable player; the channel's protocol label flags that up front.
struct PlayerView: View {
    let title: String
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @State private var status: String?
    @State private var showsTitle = true
    /// Off: the whole picture, with bars where shapes differ. On: no bars, edges cropped.
    /// On iPhone Duo's inner screen, a 16:9 stream loses about a fifth of its width.
    @AppStorage("playerFillsScreen") private var fillsScreen = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            AVPlayerContainer(url: url, fillsScreen: fillsScreen, onStatus: { status = $0 })
                .ignoresSafeArea()
            if let status {
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill").font(.largeTitle)
                    Text(status).multilineTextAlignment(.center).foregroundStyle(.secondary)
                }.padding()
            }
        }
        .overlay(alignment: .topTrailing) {
            VStack(spacing: 0) {
                Button { dismiss() } label: { controlIcon("xmark.circle.fill") }
                    .accessibilityLabel("Close")
                Button { fillsScreen.toggle() } label: {
                    controlIcon(fillsScreen ? "arrow.down.right.and.arrow.up.left"
                                            : "arrow.up.left.and.arrow.down.right")
                }
                .accessibilityLabel(fillsScreen ? "Show whole picture" : "Fill screen")
            }
        }
        .overlay(alignment: .topLeading) {
            Text(title).font(.headline).foregroundStyle(.white)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(.black.opacity(0.4), in: Capsule()).padding()
                .opacity(showsTitle ? 1 : 0)
                .allowsHitTesting(false)
        }
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .task {
            // Leave the picture clear once the viewer has seen what is playing.
            try? await Task.sleep(for: .seconds(4))
            withAnimation { showsTitle = false }
        }
    }

    private func controlIcon(_ name: String) -> some View {
        Image(systemName: name).font(.title2)
            .foregroundStyle(.white.opacity(0.85))
            .frame(width: 44, height: 44)
            .padding(.horizontal, 6)
    }
}

/// Wraps AVPlayerViewController for PiP + fullscreen + native controls, and
/// reports a user-facing message on playback failure (no silent dead player).
private struct AVPlayerContainer: UIViewControllerRepresentable {
    let url: URL
    let fillsScreen: Bool
    let onStatus: (String?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onStatus: onStatus) }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)

        let item = AVPlayerItem(url: url)
        let player = AVPlayer(playerItem: item)
        let vc = AVPlayerViewController()
        vc.player = player
        vc.allowsPictureInPicturePlayback = true
        vc.canStartPictureInPictureAutomaticallyFromInline = true
        vc.videoGravity = gravity
        context.coordinator.observe(item: item)
        player.play()
        return vc
    }

    func updateUIViewController(_ vc: AVPlayerViewController, context: Context) {
        if vc.videoGravity != gravity { vc.videoGravity = gravity }
    }

    private var gravity: AVLayerVideoGravity { fillsScreen ? .resizeAspectFill : .resizeAspect }

    static func dismantleUIViewController(_ vc: AVPlayerViewController, coordinator: Coordinator) {
        vc.player?.pause()
        coordinator.invalidate()
    }

    final class Coordinator {
        private let onStatus: (String?) -> Void
        private var statusObs: NSKeyValueObservation?
        init(onStatus: @escaping (String?) -> Void) { self.onStatus = onStatus }

        func observe(item: AVPlayerItem) {
            statusObs = item.observe(\.status, options: [.new]) { [onStatus] item, _ in
                DispatchQueue.main.async {
                    switch item.status {
                    case .failed:
                        onStatus(item.error?.localizedDescription ?? "This stream could not be played. It may be offline, geo-restricted, or in a format iOS cannot play (e.g. DASH).")
                    case .readyToPlay:
                        onStatus(nil)
                    default:
                        break
                    }
                }
            }
        }
        func invalidate() { statusObs?.invalidate(); statusObs = nil }
    }
}
