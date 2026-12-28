#if os(iOS)
import Foundation

/// Public bridge for the widget's AudioPlaybackIntents (compiled into the
/// app shell, which cannot see the internal PlayerService). The intents run
/// in the app process, so these drive the real player; NowPlayingManager
/// then rewrites the widget snapshot and reloads its timeline.
public enum PlaybackControl {
    @MainActor
    public static func togglePlayPause() {
        PlayerService.shared.togglePlayPause()
    }

    @MainActor
    public static func next() {
        PlayerService.shared.next()
    }

    @MainActor
    public static func previous() {
        PlayerService.shared.previous()
    }

    /// Plays a song from the large widget's recent list: the whole local
    /// history becomes the queue, starting at the tapped song — the same
    /// queue the home 最近播放 shelf and the recents page play.
    @MainActor
    public static func playRecent(trackID: Int) async {
        await LocalPlaybackHistory.shared.load()
        let tracks = LocalPlaybackHistory.shared.tracks
        guard let track = tracks.first(where: { $0.id == trackID }) else { return }
        PlayerService.shared.play(tracks: tracks, source: .none,
                                  startAt: track, context: .recents)
    }
}
#endif
