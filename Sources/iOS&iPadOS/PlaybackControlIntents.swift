import AppIntents
import Foundation
import WidgetKit
#if canImport(CodaCore)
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
        #if canImport(CodaCore)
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
        #if canImport(CodaCore)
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
        #if canImport(CodaCore)
        await PlaybackControl.previous()
        #endif
        WidgetCenter.shared.reloadTimelines(ofKind: "NowPlayingWidget")
        return .result()
    }
}
