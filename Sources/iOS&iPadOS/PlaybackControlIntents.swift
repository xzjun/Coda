import AppIntents
import Foundation
import WidgetKit
#if !CODA_WIDGET
import CodaCore
#endif

/// Widget playback controls. This file is compiled into BOTH the app target
/// and the CodaWidgets extension (see ios/project.yml): the widget needs the
/// intent types for `Button(intent:)`, and the app needs them because
/// `AudioPlaybackIntent` performs in the app process (background, without
/// opening the app) — that is what lets the buttons drive the real player
/// instead of a copy in the extension. In the extension the CodaCore bridge
/// is compiled out; perform() never runs there.
@available(iOS 17.0, *)
struct TogglePlaybackIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "播放/暂停"
    static var openAppWhenRun = false

    func perform() async throws -> some IntentResult {
        #if !CODA_WIDGET
        await PlaybackControl.togglePlayPause()
        #endif
        WidgetCenter.shared.reloadTimelines(ofKind: "NowPlayingWidget")
        return .result()
    }
}

@available(iOS 17.0, *)
struct NextTrackIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "下一首"
    static var openAppWhenRun = false

    func perform() async throws -> some IntentResult {
        #if !CODA_WIDGET
        await PlaybackControl.next()
        #endif
        WidgetCenter.shared.reloadTimelines(ofKind: "NowPlayingWidget")
        return .result()
    }
}

@available(iOS 17.0, *)
struct PreviousTrackIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "上一首"
    static var openAppWhenRun = false

    func perform() async throws -> some IntentResult {
        #if !CODA_WIDGET
        await PlaybackControl.previous()
        #endif
        WidgetCenter.shared.reloadTimelines(ofKind: "NowPlayingWidget")
        return .result()
    }
}

/// Tapping a row in the large / extra-large widget's recent list.
/// The track id travels as an intent parameter; perform() runs in the
/// app process like the transport intents above.
@available(iOS 17.0, *)
struct PlayRecentTrackIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "播放最近歌曲"
    static var openAppWhenRun = false

    @Parameter(title: "歌曲 ID")
    var trackID: Int

    init() {}

    init(trackID: Int) {
        self.trackID = trackID
    }

    static var parameterSummary: some ParameterSummary {
        Summary("播放最近歌曲 \(\.$trackID)")
    }

    func perform() async throws -> some IntentResult {
        #if !CODA_WIDGET
        await PlaybackControl.playRecent(trackID: trackID)
        #endif
        WidgetCenter.shared.reloadTimelines(ofKind: "NowPlayingWidget")
        return .result()
    }
}
