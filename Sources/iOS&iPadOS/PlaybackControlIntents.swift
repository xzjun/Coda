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
