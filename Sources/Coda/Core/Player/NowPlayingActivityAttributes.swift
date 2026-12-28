#if os(iOS)
import Foundation

/// Shared between the app (CodaCore) and the CodaWidgets extension, which
/// compiles this same file: App Group container + home-screen widget
/// snapshot. (Live Activity was removed; the system Now Playing surface
/// covers the lock screen / Dynamic Island.)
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

    /// App Groups a resigning tool （全能签/SideStore/AltStore) actually
    /// granted, recorded under `ALTAppGroups` in Info.plist. Re-signing
    /// rewrites the group id (usually by appending the team id), so the
    /// entitled/derived names below no longer resolve and the widget
    /// stays on idle. The tool writes this key into both the app and
    /// each appex, so both sides read the same list.
    static var resignedAppGroups: [String] {
        switch Bundle.main.object(forInfoDictionaryKey: "ALTAppGroups") {
        case let groups as [String]:
            return groups
        case let group as String:
            return [group]
        case let mapping as [String: String]:
            return Array(mapping.values)
        default:
            return []
        }
    }

    static var containerURL: URL? {
        // Order: groups the resigning tool granted (ALTAppGroups), then
        // the entitled group.com.xzjun.coda, then the bundle-derived one.
        // App and extension try the same list so they land in the same
        // container.
        var seen = Set<String>()
        let candidates = (resignedAppGroups
            + ["group.com.xzjun.coda", appGroupIdentifier])
            .filter { !$0.isEmpty && seen.insert($0).inserted }
        for id in candidates {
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
