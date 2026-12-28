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
    /// stays on idle.
    ///
    /// Some tools write the key only into the host app, not into each
    /// appex — and in the extension `Bundle.main` is the appex itself,
    /// so reading only our own Info.plist finds nothing there. Walk up
    /// from the appex (`…/Coda.app/PlugIns/CodaWidgets.appex`) to the
    /// host `.app` and read its Info.plist too. The host list comes
    /// first: in the app the host is itself, so both sides try the
    /// same groups in the same order and land in the same container.
    static var resignedAppGroups: [String] {
        var seen = Set<String>()
        return (appGroups(in: hostAppBundle) + appGroups(in: Bundle.main))
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// The `.app` bundle containing this code: `Bundle.main` in the
    /// app, the ancestor `.app` of the appex in the extension.
    private static var hostAppBundle: Bundle? {
        var url = Bundle.main.bundleURL
        for _ in 0..<4 {
            if url.pathExtension == "app" {
                return Bundle(url: url)
            }
            let parent = url.deletingLastPathComponent()
            if parent == url { break }
            url = parent
        }
        return nil
    }

    private static func appGroups(in bundle: Bundle?) -> [String] {
        switch bundle?.object(forInfoDictionaryKey: "ALTAppGroups") {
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

    /// Every group id tried, in order: groups the resigning tool
    /// granted (ALTAppGroups), then the entitled group.com.xzjun.coda,
    /// then the bundle-derived one.
    static var candidateAppGroups: [String] {
        var seen = Set<String>()
        return (resignedAppGroups
            + ["group.com.xzjun.coda", appGroupIdentifier])
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// First candidate group whose container actually resolves, with
    /// its URL. The id travels in the snapshot (`appGroup`) so a
    /// mismatch between where the app wrote and where the widget
    /// reads is visible instead of silent.
    static var resolvedContainer: (identifier: String, url: URL)? {
        for id in candidateAppGroups {
            if let url = FileManager.default
                .containerURL(forSecurityApplicationGroupIdentifier: id) {
                return (id, url)
            }
        }
        return nil
    }

    static var containerURL: URL? { resolvedContainer?.url }

    static var resolvedAppGroupIdentifier: String? {
        resolvedContainer?.identifier
    }

    /// One-line diagnosis for the widget's idle state: which group
    /// resolved (or that none did) and what ALTAppGroups said, so a
    /// screenshot of the stuck widget identifies the broken link.
    static var diagnosticDescription: String {
        let alt = resignedAppGroups.isEmpty
            ? "ALT 无"
            : "ALT " + resignedAppGroups.joined(separator: ",")
        guard let resolved = resolvedContainer else {
            return "诊断 无容器 · \(alt)"
        }
        let hasSnapshot = FileManager.default.fileExists(
            atPath: resolved.url
                .appendingPathComponent("nowplaying-widget.json").path)
        return "诊断 \(resolved.identifier)"
            + (hasSnapshot ? " · 有快照" : " · 无快照")
            + " · \(alt)"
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
        /// App Group the app resolved when writing this snapshot.
        /// Diagnostic only: if the widget reads a snapshot whose group
        /// differs from its own resolved group, the two sides are not
        /// sharing a container. Optional so older snapshots decode.
        var appGroup: String?
        /// Recently played songs for the large / extra-large widget's
        /// Apple Music-style list (newest first, current track excluded,
        /// at most five). Optional so older snapshots still decode.
        var recent: [RecentItem]?
        /// Upcoming queue for the extra-large widget's right column
        /// (next song first, play-next inserts ahead of the queue,
        /// shuffled order when shuffle is on, at most five).
        /// Optional so older snapshots still decode.
        var upcoming: [RecentItem]?

        /// One row of the recent / upcoming list. The cover travels as a small JPEG
        /// in the App Group container, like the now-playing artwork;
        /// `trackID` is what the row's play intent hands back to the app.
        struct RecentItem: Codable {
            var trackID: Int
            var title: String
            var artist: String
            var artworkFileName: String?
        }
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
