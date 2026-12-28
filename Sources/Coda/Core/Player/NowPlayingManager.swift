import Combine
import Foundation
import MediaPlayer
#if os(iOS)
import UIKit
import WidgetKit
#endif

/// System Now Playing integration: media keys, Control Center, lock-screen metadata.
@MainActor
final class NowPlayingManager {
    static let shared = NowPlayingManager()

    private weak var player: PlayerService?
    private var artworkTask: Task<Void, Never>?
    private var playbackStateCancellables: Set<AnyCancellable> = []
    private var info: [String: Any] = [:]
    #if os(iOS)
    /// Last state written to the widget snapshot, to avoid rewriting it
    /// (and reloading widget timelines) on the per-second elapsed ticks.
    private struct WidgetPush {
        var title: String
        var artist: String
        var isPlaying: Bool
        var elapsed: Double
        var artworkFileName: String?
        var updatedAt: Date
    }
    private var widgetPushState: WidgetPush?
    private var widgetArtworkFileName: String?
    /// Signature of the lyric lines last written into the widget snapshot,
    /// so interim/final lyric loads with identical lines don't each burn a
    /// timeline reload.
    private var widgetLyricSignature: String?
    /// Quality label last written into the widget snapshot (with its track
    /// title), so quality updates only reload the timeline on real changes.
    private var widgetQualitySignature: String?
    /// Recent-list rows last written into the widget snapshot (track ids
    /// + artwork names), so history/artwork updates only reload the
    /// timeline when the list actually changes.
    private var widgetRecentSignature: String?
    /// Upcoming-queue rows last written into the widget snapshot, so
    /// queue edits (play-next insert, shuffle toggle, reorder) only
    /// reload the timeline when the extra-large list actually changes.
    private var widgetUpcomingSignature: String?
    /// Recent covers already written to the App Group container, by
    /// track id; in-flight fetches are tracked so a snapshot rewrite
    /// doesn't start duplicates.
    private var widgetRecentArtwork: [Int: String] = [:]
    private var widgetRecentArtworkInFlight: Set<Int> = []
    #endif

    private init() {}

    func attach(to player: PlayerService) {
        self.player = player
        playbackStateCancellables.removeAll()
        let center = MPRemoteCommandCenter.shared()

        center.playCommand.addTarget { [weak player] _ in
            PlaybackDiagnostics.note("remote play playing=\(player?.isPlaying == true)")
            guard let player, player.hasCurrentTrack else { return .noActionableNowPlayingItem }
            if !player.isPlaying { player.togglePlayPause() }
            return .success
        }
        center.pauseCommand.addTarget { [weak player] _ in
            PlaybackDiagnostics.note("remote pause playing=\(player?.isPlaying == true)")
            guard let player, player.hasCurrentTrack else { return .noActionableNowPlayingItem }
            if player.isPlaying { player.togglePlayPause() }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak player] _ in
            PlaybackDiagnostics.note("remote togglePlayPause playing=\(player?.isPlaying == true)")
            guard let player, player.hasCurrentTrack else { return .noActionableNowPlayingItem }
            player.togglePlayPause()
            return .success
        }
        center.nextTrackCommand.addTarget { [weak player] _ in
            player?.next()
            return .success
        }
        center.previousTrackCommand.addTarget { [weak player] _ in
            player?.previous()
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak player] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            player?.seek(to: event.positionTime)
            return .success
        }

        // Like feedback (Control Center long-press / CarPlay; isActive = hearted)
        center.likeCommand.isEnabled = true
        center.likeCommand.localizedTitle = String(localized: "喜欢")
        center.likeCommand.localizedShortTitle = String(localized: "喜欢")
        center.likeCommand.addTarget { [weak player] _ in
            guard let track = player?.currentTrack else { return .noActionableNowPlayingItem }
            Task { @MainActor in
                await AccountStore.shared.toggleLike(trackID: track.id)
                NowPlayingManager.shared.refreshLikeState()
            }
            return .success
        }

        // NB: we deliberately do NOT register skipForward/skipBackward (±15s).
        // Enabling those commands makes iOS show "back 15s / forward 15s" on the
        // lock screen and Dynamic Island *instead of* previous/next track — a
        // podcast-style layout that's wrong for a music player and hid the
        // skip-track buttons (#83, #87). Previous/next above stay the system
        // media buttons everywhere, including CarPlay.

        // Shuffle / Repeat — backs the shuffle and repeat buttons on the CarPlay Now Playing screen.
        center.changeShuffleModeCommand.addTarget { [weak player] event in
            guard let player,
                  let event = event as? MPChangeShuffleModeCommandEvent else { return .commandFailed }
            let wantOn = event.shuffleType != .off
            if player.shuffleEnabled != wantOn { player.toggleShuffle() }
            return .success
        }
        center.changeRepeatModeCommand.addTarget { [weak player] event in
            guard let player,
                  let event = event as? MPChangeRepeatModeCommandEvent else { return .commandFailed }
            // MPRepeatType: .off / .one / .all → RepeatMode: .off / .one / .all
            let target: RepeatMode? = switch event.repeatType {
                case .off:  .off
                case .one:  .one
                case .all:  .all
                default:    nil
            }
            if let target, player.repeatMode != target { player.repeatMode = target }
            return .success
        }

        #if os(macOS)
        // Shuffle is one of the queue orders on macOS (`shuffleEnabled` is
        // derived), so observe the order and map it back to on/off.
        player.$queueOrder
            .map { $0 == .shuffled }
            .removeDuplicates()
            .sink { enabled in
                center.changeShuffleModeCommand.currentShuffleType = enabled ? .items : .off
            }
            .store(in: &playbackStateCancellables)
        #else
        player.$shuffleEnabled
            .removeDuplicates()
            .sink { enabled in
                center.changeShuffleModeCommand.currentShuffleType = enabled ? .items : .off
            }
            .store(in: &playbackStateCancellables)
        #endif

        player.$repeatMode
            .removeDuplicates()
            .sink { mode in
                center.changeRepeatModeCommand.currentRepeatType = switch mode {
                case .off: .off
                case .one: .one
                case .all: .all
                }
            }
            .store(in: &playbackStateCancellables)

        #if os(iOS)
        // Lyrics load asynchronously after the track starts (and can be
        // replaced when the user picks another source), well after the
        // track-change snapshot was written. Rewrite the widget snapshot
        // when they land so the medium widget gets its lyric timeline.
        // Nil (track change clearing the old lyrics) is skipped: the
        // track-change push already wrote a lyric-less snapshot.
        player.$lyrics
            .sink { [weak self] lyrics in
                guard let self, lyrics != nil else { return }
                self.refreshWidgetSnapshotFromPlayer()
            }
            .store(in: &playbackStateCancellables)

        // The served quality often resolves after the track-change
        // snapshot (and changes again on a quality switch), so rewrite
        // the snapshot when it lands; the signature check inside keeps
        // duplicate values from burning timeline reloads.
        player.$servedQuality
            .removeDuplicates()
            .sink { [weak self] _ in self?.refreshWidgetSnapshotForQualityChange() }
            .store(in: &playbackStateCancellables)
        player.$externalQualityTitle
            .removeDuplicates()
            .sink { [weak self] _ in self?.refreshWidgetSnapshotForQualityChange() }
            .store(in: &playbackStateCancellables)

        // The large widget's recent list comes from the local history,
        // which loads asynchronously and grows as songs play. Rewrite
        // the snapshot when it changes; the signature check inside
        // keeps unchanged lists from burning timeline reloads.
        LocalPlaybackHistory.shared.$records
            .sink { [weak self] _ in self?.refreshWidgetSnapshotForRecentChange() }
            .store(in: &playbackStateCancellables)
        Task {
            await LocalPlaybackHistory.shared.load()
            refreshWidgetSnapshotForRecentChange()
        }

        // The extra-large widget's right column is the upcoming queue.
        // It changes without a track change (play-next insert, shuffle
        // toggle, queue edit), so watch the queue inputs. @Published
        // fires before the value lands, hence the hop to the main
        // queue: by delivery time `upcomingTracks` reads the new queue.
        Publishers.MergeMany([
            player.$queue.map { _ in }.eraseToAnyPublisher(),
            player.$shuffledQueue.map { _ in }.eraseToAnyPublisher(),
            player.$playNextList.map { _ in }.eraseToAnyPublisher(),
            player.$currentIndex.map { _ in }.eraseToAnyPublisher(),
            player.$shuffleEnabled.map { _ in }.eraseToAnyPublisher(),
            player.$fmUpcoming.map { _ in }.eraseToAnyPublisher(),
            player.$isFMMode.map { _ in }.eraseToAnyPublisher(),
        ])
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _ in self?.refreshWidgetSnapshotForUpcomingChange() }
        .store(in: &playbackStateCancellables)
        #endif
    }

    /// Reflects the current track's hearted state on the like command.
    func refreshLikeState() {
        guard let track = player?.currentTrack else {
            MPRemoteCommandCenter.shared().likeCommand.isActive = false
            return
        }
        MPRemoteCommandCenter.shared().likeCommand.isActive =
            AccountStore.shared.isLiked(track.id)
    }

    func updateMetadata(for track: Track, duration: TimeInterval) {
        info = [
            MPMediaItemPropertyTitle: track.name,
            MPMediaItemPropertyArtist: track.artistNames,
            MPMediaItemPropertyAlbumTitle: track.album.name,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: 0.0,
            MPNowPlayingInfoPropertyPlaybackRate: 1.0,
            // Declare the session as audio so system surfaces treat it as a
            // complete now-playing app (best-effort hardening for #36/#40).
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = .playing
        refreshLikeState()
        #if os(iOS)
        widgetArtworkFileName = nil
        pushWidgetSnapshot(title: track.name, artist: track.artistNames, album: track.album.name,
                         isPlaying: true, elapsed: 0, duration: duration, force: true)
        #endif

        artworkTask?.cancel()
        // 1024px: the lock screen's tap-to-fullscreen artwork presentation
        // needs high-resolution art to engage.
        guard let url = track.album.picUrl?.resizedImageURL(1024) else { return }
        artworkTask = Task { [weak self] in
            let apply: ImageCache.CachedImageHandler = { [weak self] image in
                guard let self, !Task.isCancelled else { return }
                let artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
                self.info[MPMediaItemPropertyArtwork] = artwork
                MPNowPlayingInfoCenter.default().nowPlayingInfo = self.info
                #if os(iOS)
                self.writeWidgetArtwork(image, track: track, duration: duration)
                #endif
            }
            if let image = await ImageCache.shared.image(for: url, onCachedImage: apply) {
                apply(image)
            }
        }
    }

    func updateElapsed(_ elapsed: TimeInterval, rate: Double) {
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = elapsed
        info[MPNowPlayingInfoPropertyPlaybackRate] = rate
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = rate > 0 ? .playing : .paused
        #if os(iOS)
        if let track = player?.currentTrack {
            let duration = (info[MPMediaItemPropertyPlaybackDuration] as? TimeInterval) ?? track.duration
            pushWidgetSnapshot(title: track.name, artist: track.artistNames, album: track.album.name,
                             isPlaying: rate > 0, elapsed: elapsed, duration: duration, force: false)
        }
        #endif
    }

    func clear() {
        artworkTask?.cancel()
        artworkTask = nil
        info = [:]
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
        MPRemoteCommandCenter.shared().likeCommand.isActive = false
        #if os(iOS)
        clearWidgetSnapshot()
        #endif
    }

    #if os(iOS)
    // MARK: - Home-screen widget snapshot

    private func pushWidgetSnapshot(title: String, artist: String, album: String,
                                  isPlaying: Bool, elapsed: Double, duration: Double, force: Bool) {
        let now = Date()
        // A seek re-anchors the widget's lyric timeline, so it counts as a
        // real change even though title/play-state are unchanged.
        let seeked: Bool = {
            guard let last = widgetPushState, last.title == title, last.artist == artist,
                  last.isPlaying == isPlaying else { return false }
            let predicted = last.isPlaying
                ? last.elapsed + now.timeIntervalSince(last.updatedAt)
                : last.elapsed
            return abs(elapsed - predicted) >= 2
        }()
        // Widget snapshot only on real changes, not per-second ticks.
        if force || seeked || widgetPushState?.title != title || widgetPushState?.artist != artist
            || widgetPushState?.isPlaying != isPlaying
            || widgetPushState?.artworkFileName != widgetArtworkFileName {
            writeWidgetSnapshot(title: title, artist: artist, album: album,
                                isPlaying: isPlaying, elapsed: elapsed, duration: duration,
                                updatedAt: now)
        }
        widgetPushState = WidgetPush(
            title: title, artist: artist, isPlaying: isPlaying, elapsed: elapsed,
            artworkFileName: widgetArtworkFileName, updatedAt: now)
    }

    private func clearWidgetSnapshot() {
        widgetPushState = nil
        widgetArtworkFileName = nil
        widgetLyricSignature = nil
        widgetQualitySignature = nil
        widgetRecentSignature = nil
        widgetUpcomingSignature = nil
        if let url = NowPlayingActivityShared.widgetSnapshotURL {
            try? FileManager.default.removeItem(at: url)
        }
        WidgetCenter.shared.reloadTimelines(ofKind: "NowPlayingWidget")
    }

    /// Rewrites the widget snapshot from the player's current state; used
    /// when lyrics arrive after the track-change snapshot was written.
    private func refreshWidgetSnapshotFromPlayer() {
        guard let player, let track = player.currentTrack, let parsed = player.lyrics else { return }
        // Interim and final lyric loads often carry identical lines; only
        // the first one needs a timeline reload.
        let lines = parsed.lines.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
        let shift = player.lyricsTimeOffset + 0.2
        let signature = lines.isEmpty || parsed.isInstrumental ? nil
            : "\(track.name)|\(lines.count)|\(max((lines.first?.time ?? 0) - shift, 0))|\(max((lines.last?.time ?? 0) - shift, 0))|\(lines.first?.text ?? "")"
        guard signature != widgetLyricSignature else { return }
        writeWidgetSnapshot(title: track.name, artist: track.artistNames, album: track.album.name,
                            isPlaying: player.isPlaying, elapsed: player.livePlaybackTime,
                            duration: player.duration, updatedAt: Date())
    }

    /// Short label for the widget's quality capsule, from the same served
    /// tier the in-app badge reads (`servedQuality`), named the way the
    /// tiers are spoken of (128k/192k/320k/FLAC/Hi-Res). Falls back to a
    /// third-party stream's reported title head ("无损" from
    /// "无损 · 937 kbps") when no tier was reported.
    private var widgetQualityLabel: String? {
        guard let player else { return nil }
        if let raw = player.servedQuality, let quality = AudioQuality(rawValue: raw) {
            switch quality {
            case .standard: return "标准"
            case .higher: return "较高"
            case .exhigh: return "极高"
            case .lossless: return "无损"
            case .hires: return "Hi-Res"
            case .jyeffect, .sky, .jymaster: return quality.displayName
            }
        }
        if let title = player.externalQualityTitle?
            .components(separatedBy: "·").first?
            .trimmingCharacters(in: .whitespaces), !title.isEmpty {
            return title
        }
        return nil
    }

    /// Rewrites the widget snapshot when the served quality lands or
    /// changes after the track-change snapshot was written.
    private func refreshWidgetSnapshotForQualityChange() {
        guard let player, let track = player.currentTrack else { return }
        let signature = widgetQualityLabel.map { "\(track.name)|\($0)" }
        guard signature != widgetQualitySignature else { return }
        writeWidgetSnapshot(title: track.name, artist: track.artistNames, album: track.album.name,
                            isPlaying: player.isPlaying, elapsed: player.livePlaybackTime,
                            duration: player.duration, updatedAt: Date())
    }

    private func writeWidgetSnapshot(title: String, artist: String, album: String,
                                     isPlaying: Bool, elapsed: Double, duration: Double,
                                     updatedAt: Date) {
        guard let url = NowPlayingActivityShared.widgetSnapshotURL else { return }
        // Only attach lyrics that belong to the track being written: on a
        // track change the player clears `lyrics` before the new track's
        // snapshot, so a non-nil value here is the current track's (the
        // title check covers the artwork-refresh path racing a skip).
        var lyricLines: [NowPlayingActivityShared.WidgetSnapshot.LyricLine]?
        if let player, player.currentTrack?.name == title, let parsed = player.lyrics,
           !parsed.isInstrumental {
            // Match the in-app line-lyric clock: lines lead by 0.2s, plus
            // the user's per-track timing offset.
            let shift = player.lyricsTimeOffset + 0.2
            let lines = parsed.lines
                .filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
                .map { NowPlayingActivityShared.WidgetSnapshot.LyricLine(
                    time: max($0.time - shift, 0), text: $0.text) }
                .sorted { $0.time < $1.time }
            if !lines.isEmpty { lyricLines = lines }
        }
        let signature = lyricLines.map {
            "\(title)|\($0.count)|\($0.first?.time ?? 0)|\($0.last?.time ?? 0)|\($0.first?.text ?? "")"
        }
        widgetLyricSignature = signature
        // Same ownership guard as the lyrics: only label the snapshot
        // with the quality of the track it describes.
        let quality = player?.currentTrack?.name == title ? widgetQualityLabel : nil
        widgetQualitySignature = quality.map { "\(title)|\($0)" }
        // Recent list for the large / extra-large widget: newest first,
        // current track excluded (it is the header), at most six (extra-large shows two columns of three).
        let currentID = player?.currentTrack?.name == title
            ? player?.currentTrack?.id : nil
        let recentTracks = Array(LocalPlaybackHistory.shared.records
            .map(\.song)
            .filter { $0.id != currentID }
            .prefix(6))
        let recent = recentTracks.map { track in
            NowPlayingActivityShared.WidgetSnapshot.RecentItem(
                trackID: track.id, title: track.name,
                artist: track.artistNames,
                artworkFileName: widgetRecentArtworkFileName(for: track.id))
        }
        widgetRecentSignature = Self.recentSignature(recent)
        // Upcoming queue for the extra-large widget's right column:
        // next song first. `upcomingTracks` already puts play-next
        // inserts ahead of the active (possibly shuffled) queue;
        // personal FM roams its own list instead. Only when this
        // snapshot describes the current track, like the lyrics.
        let upcomingTracks: [Track] = {
            guard let player, player.currentTrack?.name == title else { return [] }
            let queue = player.isFMMode ? player.fmUpcoming : player.upcomingTracks
            return Array(queue.prefix(5))
        }()
        let upcoming = upcomingTracks.map { track in
            NowPlayingActivityShared.WidgetSnapshot.RecentItem(
                trackID: track.id, title: track.name,
                artist: track.artistNames,
                artworkFileName: widgetRecentArtworkFileName(for: track.id))
        }
        widgetUpcomingSignature = Self.recentSignature(upcoming)
        let snapshot = NowPlayingActivityShared.WidgetSnapshot(
            title: title, artist: artist, album: album, isPlaying: isPlaying,
            artworkFileName: widgetArtworkFileName, updatedAt: updatedAt,
            elapsed: elapsed, duration: duration > 0 ? duration : nil,
            lyricLines: lyricLines, quality: quality,
            appGroup: NowPlayingActivityShared.resolvedAppGroupIdentifier,
            recent: recent.isEmpty ? nil : recent,
            upcoming: upcoming.isEmpty ? nil : upcoming)
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        WidgetCenter.shared.reloadTimelines(ofKind: "NowPlayingWidget")
        // Row covers for both lists; a song can be in each, fetch once.
        var seen = Set<Int>()
        fetchWidgetRecentArtwork(for: (recentTracks + upcomingTracks)
            .filter { seen.insert($0.id).inserted })
    }

    private static func recentSignature(
        _ recent: [NowPlayingActivityShared.WidgetSnapshot.RecentItem]
    ) -> String {
        recent.map { "\($0.trackID):\($0.artworkFileName ?? "-")" }
            .joined(separator: ",")
    }

    /// Cover file for a recent row if it is already in the container
    /// (written this launch or a previous one).
    private func widgetRecentArtworkFileName(for trackID: Int) -> String? {
        if let name = widgetRecentArtwork[trackID] { return name }
        let name = "widget-recent-\(trackID).jpg"
        guard let container = NowPlayingActivityShared.containerURL,
              FileManager.default.fileExists(
                atPath: container.appendingPathComponent(name).path)
        else { return nil }
        widgetRecentArtwork[trackID] = name
        return name
    }

    /// Rewrites the widget snapshot when the recent list changes
    /// (history loaded, a new song recorded, a cover landed).
    private func refreshWidgetSnapshotForRecentChange() {
        guard let player, let track = player.currentTrack else { return }
        let recent = LocalPlaybackHistory.shared.records
            .map(\.song)
            .filter { $0.id != track.id }
            .prefix(6)
            .map { song in
                NowPlayingActivityShared.WidgetSnapshot.RecentItem(
                    trackID: song.id, title: song.name,
                    artist: song.artistNames,
                    artworkFileName: widgetRecentArtworkFileName(for: song.id))
            }
        guard Self.recentSignature(recent) != widgetRecentSignature else { return }
        writeWidgetSnapshot(title: track.name, artist: track.artistNames, album: track.album.name,
                            isPlaying: player.isPlaying, elapsed: player.livePlaybackTime,
                            duration: player.duration, updatedAt: Date())
    }

    /// Rewrites the widget snapshot when the upcoming queue changes
    /// (play-next insert, shuffle toggle, queue edit, a cover landing).
    private func refreshWidgetSnapshotForUpcomingChange() {
        guard let player, let track = player.currentTrack else { return }
        let queue = player.isFMMode ? player.fmUpcoming : player.upcomingTracks
        let upcoming = queue.prefix(5).map { song in
            NowPlayingActivityShared.WidgetSnapshot.RecentItem(
                trackID: song.id, title: song.name,
                artist: song.artistNames,
                artworkFileName: widgetRecentArtworkFileName(for: song.id))
        }
        guard Self.recentSignature(upcoming) != widgetUpcomingSignature else { return }
        writeWidgetSnapshot(title: track.name, artist: track.artistNames, album: track.album.name,
                            isPlaying: player.isPlaying, elapsed: player.livePlaybackTime,
                            duration: player.duration, updatedAt: Date())
    }

    /// Recent-row covers travel as small JPEGs in the App Group
    /// container, like the now-playing artwork; the widget cannot
    /// fetch remote images. When a cover lands the snapshot is
    /// rewritten so the row picks it up.
    private func fetchWidgetRecentArtwork(for tracks: [Track]) {
        let missing = tracks.filter {
            widgetRecentArtworkFileName(for: $0.id) == nil
                && !widgetRecentArtworkInFlight.contains($0.id)
                && $0.album.picUrl != nil
        }
        guard !missing.isEmpty,
              let container = NowPlayingActivityShared.containerURL else { return }
        for track in missing { widgetRecentArtworkInFlight.insert(track.id) }
        Task { [weak self] in
            var landed = false
            for track in missing {
                guard let url = track.album.picUrl?.resizedImageURL(200),
                      let image = await ImageCache.shared.image(for: url)
                else { continue }
                let name = "widget-recent-\(track.id).jpg"
                let target = CGSize(width: 160, height: 160)
                let resized = UIGraphicsImageRenderer(size: target).image { _ in
                    image.draw(in: CGRect(origin: .zero, size: target))
                }
                guard let data = resized.jpegData(compressionQuality: 0.8),
                      (try? data.write(
                        to: container.appendingPathComponent(name),
                        options: [.atomic,
                                  .completeFileProtectionUntilFirstUserAuthentication])) != nil
                else { continue }
                self?.widgetRecentArtwork[track.id] = name
                landed = true
            }
            guard let self else { return }
            for track in missing {
                self.widgetRecentArtworkInFlight.remove(track.id)
            }
            if landed {
                self.refreshWidgetSnapshotForRecentChange()
                self.refreshWidgetSnapshotForUpcomingChange()
            }
        }
    }

    /// The widget cannot fetch remote images, so the cover travels as a
    /// small JPEG in the App Group container.
    private func writeWidgetArtwork(_ image: PlatformImage, track: Track, duration: TimeInterval) {
        guard let container = NowPlayingActivityShared.containerURL else { return }
        let name = "nowplaying-artwork-\(track.id).jpg"
        let target = CGSize(width: 200, height: 200)
        let renderer = UIGraphicsImageRenderer(size: target)
        let resized = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
        guard let data = resized.jpegData(compressionQuality: 0.8) else { return }
        do {
            try data.write(to: container.appendingPathComponent(name), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            return
        }
        widgetArtworkFileName = name
        // Only refresh if this track is still the one playing.
        guard player?.currentTrack?.id == track.id, let last = widgetPushState else { return }
        // Live position, not the last push's: this snapshot re-anchors the
        // widget lyric timeline.
        pushWidgetSnapshot(title: track.name, artist: track.artistNames, album: track.album.name,
                         isPlaying: last.isPlaying, elapsed: player?.livePlaybackTime ?? last.elapsed,
                         duration: duration, force: true)
    }
    #endif
}
