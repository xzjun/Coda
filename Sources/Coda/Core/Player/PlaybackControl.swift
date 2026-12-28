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
}
#endif
