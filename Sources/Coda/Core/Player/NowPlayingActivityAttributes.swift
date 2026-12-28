#if os(iOS)
import ActivityKit
import Foundation

/// Shared between the app (CodaCore) and the CodaWidgets extension, which
/// compiles this same file. Keep the type name and ContentState shape stable:
/// ActivityKit matches the two copies by name across processes.
@available(iOS 16.1, *)
struct NowPlayingActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var title: String
        var artist: String
        var album: String
        var isPlaying: Bool
        /// Playback position at `updatedAt`, seconds.
        var elapsed: Double
        var duration: Double
        /// Artwork file inside the App Group container (state payloads are
        /// capped at 4 KB, so the image itself cannot travel in the state).
        var artworkFileName: String?
        var updatedAt: Date
    }
}

enum NowPlayingActivityShared {
    /// Must match the App Group in both entitlements files
    /// (`group.$(CODA_BUNDLE_IDENTIFIER)`). Derived from the running bundle
    /// so a locally changed bundle id still resolves: the widget strips its
    /// `.widgets` suffix to get the app's id.
    static var appGroupIdentifier: String {
        var bundleID = Bundle.main.bundleIdentifier ?? "wow.caicai.coda"
        if bundleID.hasSuffix(".widgets") {
            bundleID = String(bundleID.dropLast(".widgets".count))
        }
        return "group.\(bundleID)"
    }

    static var containerURL: URL? {
        // Entitlements pin group.com.xzjun.coda; resigning tools may change
        // the bundle id, which would make the derived group mismatch the
        // entitlement and containerURL nil (widget idle, blue LA artwork).
        // Try the entitled group first, then the derived one; app and
        // extension try the same list so they land in the same container.
        for id in ["group.com.xzjun.coda", appGroupIdentifier] {
            if let url = FileManager.default
                .containerURL(forSecurityApplicationGroupIdentifier: id) {
                return url
            }
        }
        return nil
    }

    /// Home-screen widget snapshot, written by the app on every
    /// Now Playing push and read by the widget's timeline provider.
    struct WidgetSnapshot: Codable {
        /// One timed lyric line; `time` is seconds into the track, already
        /// adjusted for the in-app lyric lead/offset so the widget can use
        /// it verbatim.
        struct LyricLine: Codable {
            var time: Double
            var text: String
        }

        var title: String
        var artist: String
        var album: String
        var isPlaying: Bool
        var artworkFileName: String?
        var updatedAt: Date
        /// Playback position at `updatedAt`, seconds. Optional so snapshots
        /// written by older builds still decode.
        var elapsed: Double?
        var duration: Double?
        /// The whole track's timed lines, when lyrics have loaded. The
        /// widget turns these into pre-scheduled timeline entries, so the
        /// lyric rolls line by line without the app reloading the timeline
        /// on every line (which WidgetKit would throttle).
        var lyricLines: [LyricLine]?
        /// Short served-quality label for the medium widget's corner
        /// capsule ("320k", "FLAC", "Hi-Res"…), nil when the stream's
        /// quality is unknown. Optional so older snapshots still decode.
        var quality: String?
    }

    static var widgetSnapshotURL: URL? {
        containerURL?.appendingPathComponent("nowplaying-widget.json")
    }

    static func readWidgetSnapshot() -> WidgetSnapshot? {
        guard let url = widgetSnapshotURL,
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(WidgetSnapshot.self, from: data)
    }
}
#endif
