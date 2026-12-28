import AppIntents
#if !CODA_WIDGET
import CodaCore
#endif

/// Widget playback keys (上一曲 / 播放暂停 / 下一曲). This file is compiled
/// into both the app and the CodaWidgets extension: the widget needs the
/// types for `Button(intent:)`, but `perform()` runs in the app process,
/// where it drives the player through the public `PlaybackControl` bridge.
/// The extension copy (CODA_WIDGET) must not import CodaCore — the module
/// is visible to it but not linked, which fails the extension build.

@available(iOS 17.0, *)
struct PreviousTrackIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "上一曲"
    static var openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult {
        #if !CODA_WIDGET
        await PlaybackControl.previous()
        #endif
        return .result()
    }
}

@available(iOS 17.0, *)
struct TogglePlaybackIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "播放/暂停"
    static var openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult {
        #if !CODA_WIDGET
        await PlaybackControl.togglePlayPause()
        #endif
        return .result()
    }
}

@available(iOS 17.0, *)
struct NextTrackIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "下一曲"
    static var openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult {
        #if !CODA_WIDGET
        await PlaybackControl.next()
        #endif
        return .result()
    }
}

/// Row tap in the large / extra-large widget's 最近播放 list. Same
/// dual-target arrangement as the playback keys above; `perform()` runs
/// in the app and plays the local-history queue from the tapped song.
@available(iOS 17.0, *)
struct PlayRecentTrackIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "播放最近播放"
    static var openAppWhenRun: Bool = false

    @Parameter(title: "歌曲 ID")
    var trackID: Int

    init() {
        trackID = 0
    }

    init(trackID: Int) {
        self.trackID = trackID
    }

    static var parameterSummary: some ParameterSummary {
        Summary("播放歌曲 \(\.$trackID)")
    }

    func perform() async throws -> some IntentResult {
        #if !CODA_WIDGET
        await PlaybackControl.playRecent(trackID: trackID)
        #endif
        return .result()
    }
}

/// Row tap in the extra-large widget's 即将播放 list: jump the queue
/// to that row. Index + trackID identify the occurrence, so a repeated
/// song selects the row that was tapped.
@available(iOS 17.0, *)
struct PlayUpcomingTrackIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "播放即将播放"
    static var openAppWhenRun: Bool = false

    @Parameter(title: "队列位置")
    var index: Int

    @Parameter(title: "歌曲 ID")
    var trackID: Int

    init() {
        index = 0
        trackID = 0
    }

    init(index: Int, trackID: Int) {
        self.index = index
        self.trackID = trackID
    }

    static var parameterSummary: some ParameterSummary {
        Summary("播放队列第 \(\.$index) 首 \(\.$trackID)")
    }

    func perform() async throws -> some IntentResult {
        #if !CODA_WIDGET
        await PlaybackControl.playUpcoming(index: index, trackID: trackID)
        #endif
        return .result()
    }
}
