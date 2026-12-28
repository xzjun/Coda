import SwiftUI
import UIKit
import WidgetKit

/// Home-screen Now Playing widget, Apple Music style: artwork fills the
/// widget, text sits on a gradient over it. Data comes from the App Group
/// snapshot the app writes on every Now Playing push (see NowPlayingManager).
struct NowPlayingWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "NowPlayingWidget", provider: Provider()) { entry in
            NowPlayingWidgetView(entry: entry)
        }
        .configurationDisplayName("正在播放")
        .description("显示当前歌曲封面、歌名、歌手和歌词")
        .supportedFamilies(Self.families)
        .contentMarginsDisabled()
    }

    /// `.systemExtraLargePortrait` (the tall iPhone size) only exists in
    /// the iOS 27 SDK, which ships with Xcode 27 / Swift 6.4. On older
    /// toolchains (Xcode 26.5 = Swift 6.3, iOS 26.5 SDK) the case does
    /// not exist at all, so `#available` alone would not compile — gate
    /// on the compiler first, then on the OS at runtime. Built with
    /// Xcode 26.5 the widget simply never offers the portrait size;
    /// building with Xcode 27 enables it on iOS 27+.
    private static var families: [WidgetFamily] {
        var families: [WidgetFamily] = [
            .systemSmall, .systemMedium, .systemLarge, .systemExtraLarge,
        ]
        #if compiler(>=6.4)
        if #available(iOS 27.0, *) {
            families.append(.systemExtraLargePortrait)
        }
        #endif
        return families
    }

    struct Entry: TimelineEntry {
        let date: Date
        let snapshot: NowPlayingActivityShared.WidgetSnapshot?
        /// Lyric line active at `date` (medium widget only displays it),
        /// plus the following line shown dimmed underneath.
        var lyricLine: String?
        var nextLyricLine: String?
        /// App Group diagnosis shown under 暂无播放 when no snapshot
        /// could be read (see `diagnosticDescription`).
        var diagnostic: String?
    }

    struct Provider: TimelineProvider {
        func placeholder(in context: Context) -> Entry {
            Entry(date: Date(), snapshot: nil)
        }

        func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
            let now = Date()
            let snapshot = NowPlayingActivityShared.readWidgetSnapshot()
            let lyric = Self.lyric(at: now, in: snapshot)
            completion(Entry(date: now, snapshot: snapshot,
                             lyricLine: lyric.current, nextLyricLine: lyric.next,
                             diagnostic: snapshot == nil
                                 ? NowPlayingActivityShared.diagnosticDescription
                                 : nil))
        }

        func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
            let now = Date()
            guard var snapshot = NowPlayingActivityShared.readWidgetSnapshot() else {
                // The app reloads timelines on track/play-state changes; the
                // hourly refresh is only a safety net.
                completion(Timeline(
                    entries: [Entry(
                        date: now, snapshot: nil,
                        diagnostic: NowPlayingActivityShared.diagnosticDescription)],
                    policy: .after(now.addingTimeInterval(3600))))
                return
            }
            // Entries carry the snapshot for display; strip the lyric lines
            // so each of the (potentially ~80) entries doesn't duplicate
            // the whole song's lyrics in the timeline archive.
            let lines = snapshot.lyricLines ?? []
            snapshot.lyricLines = nil
            let elapsed = snapshot.elapsed ?? 0
            // Position in the track right now, projected from the anchor
            // the app wrote. Paused snapshots don't advance.
            let position = snapshot.isPlaying
                ? elapsed + now.timeIntervalSince(snapshot.updatedAt)
                : elapsed
            let duration = snapshot.duration ?? lines.last?.time ?? 0
            // Stale snapshot (app killed mid-song, no reload since): past
            // the end of the track the lyric would be wrong, so drop it.
            guard !lines.isEmpty, position <= duration + 5 else {
                completion(Timeline(entries: [Entry(date: now, snapshot: snapshot)],
                                    policy: .after(now.addingTimeInterval(3600))))
                return
            }
            guard snapshot.isPlaying else {
                let lyric = Self.lyric(atPosition: position, in: lines)
                let entry = Entry(date: now, snapshot: snapshot,
                                  lyricLine: lyric.current, nextLyricLine: lyric.next)
                // Resume/seek/track-change reload the timeline from the app.
                completion(Timeline(entries: [entry],
                                    policy: .after(now.addingTimeInterval(3600))))
                return
            }
            // Pre-schedule one entry per upcoming lyric line. The system
            // flips through these on its own — no per-line reload, so the
            // rolling lyric doesn't burn the WidgetKit refresh budget.
            // Entry dates are best-effort: the system may render a line a
            // little late, it just can't be early.
            var entries: [Entry] = []
            let current = Self.lyric(atPosition: position, in: lines)
            entries.append(Entry(date: now, snapshot: snapshot,
                                 lyricLine: current.current, nextLyricLine: current.next))
            for (index, line) in lines.enumerated() where line.time > position {
                // Wall-clock moment this line starts, from the anchor.
                let date = snapshot.updatedAt.addingTimeInterval(line.time - elapsed)
                guard date > now else { continue }
                entries.append(Entry(
                    date: date, snapshot: snapshot,
                    lyricLine: line.text,
                    nextLyricLine: index + 1 < lines.count ? lines[index + 1].text : nil))
                if entries.count >= 100 { break }
            }
            // Ask again at the end of the track; normally the app has
            // already reloaded with the next song by then.
            let end = snapshot.updatedAt.addingTimeInterval(max(duration - elapsed, 60))
            completion(Timeline(entries: entries, policy: .after(max(end, now.addingTimeInterval(60)))))
        }

        private static func lyric(at date: Date,
                                  in snapshot: NowPlayingActivityShared.WidgetSnapshot?)
            -> (current: String?, next: String?) {
            guard let snapshot, let lines = snapshot.lyricLines, !lines.isEmpty else {
                return (nil, nil)
            }
            let elapsed = snapshot.elapsed ?? 0
            let position = snapshot.isPlaying
                ? elapsed + date.timeIntervalSince(snapshot.updatedAt)
                : elapsed
            if let duration = snapshot.duration, position > duration + 5 {
                return (nil, nil)
            }
            return lyric(atPosition: position, in: lines)
        }

        private static func lyric(atPosition position: Double,
                                  in lines: [NowPlayingActivityShared.WidgetSnapshot.LyricLine])
            -> (current: String?, next: String?) {
            var current: String?
            for (index, line) in lines.enumerated() {
                if line.time <= position {
                    current = line.text
                } else {
                    return (current, line.text)
                }
                if index == lines.count - 1 {
                    return (current, nil)
                }
            }
            return (current, nil)
        }
    }
}

private struct NowPlayingWidgetView: View {
    let entry: NowPlayingWidget.Entry
    @Environment(\.widgetFamily) private var family

    private var snapshot: NowPlayingActivityShared.WidgetSnapshot? { entry.snapshot }

    /// Content margins are disabled (see configuration) so the cover
    /// bleeds to the widget corners; inset text/controls ourselves.
    private var contentPadding: CGFloat { 16 }

    private var artwork: UIImage? {
        guard let fileName = snapshot?.artworkFileName,
              let container = NowPlayingActivityShared.containerURL else { return nil }
        return UIImage(contentsOfFile: container.appendingPathComponent(fileName).path)
    }

    /// True only for the iOS 27 tall iPhone family; always false when
    /// built with an older SDK (see `NowPlayingWidget.families`).
    private var isExtraLargePortrait: Bool {
        #if compiler(>=6.4)
        if #available(iOS 27.0, *) {
            return family == .systemExtraLargePortrait
        }
        #endif
        return false
    }

    var body: some View {
        Group {
            if let snapshot {
                if isExtraLargePortrait {
                    extraLargePortrait(snapshot)
                } else {
                    switch family {
                    case .systemExtraLarge:
                        extraLarge(snapshot)
                    case .systemLarge:
                        large(snapshot)
                    case .systemMedium:
                        medium(snapshot)
                    default:
                        small(snapshot)
                    }
                }
            } else if isExtraLargePortrait {
                idleLarge
            } else {
                switch family {
                case .systemExtraLarge:
                    idleExtraLarge
                case .systemLarge:
                    idleLarge
                case .systemMedium:
                    idleMedium
                default:
                    idleSmall
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .widgetContainerBackground { background }
    }

    private func artworkView(_ image: UIImage) -> some View {
        Image(uiImage: image).resizable().scaledToFill()
    }

    // MARK: - Backgrounds

    /// Small: sharp artwork full-bleed with a bottom gradient for the text.
    /// Medium: the same artwork blurred and darkened behind the info column.
    /// No artwork / idle: accent gradient with a note watermark.
    @ViewBuilder
    private var background: some View {
        GeometryReader { geo in
            ZStack {
                Color.black
                if let artwork {
                    artworkView(artwork)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .blur(radius: family == .systemSmall ? 0 : 40)
                        // Scale past the edges so the blur's transparent
                        // fringe never shows as a dark rim.
                        .scaleEffect(family == .systemSmall ? 1.15 : 1.3)
                        .clipped()
                    if family == .systemLarge || family == .systemExtraLarge
                        || isExtraLargePortrait {
                        // The recent list needs a calmer backdrop than
                        // the medium info column.
                        LinearGradient(
                            colors: [.black.opacity(0.30), .black.opacity(0.48)],
                            startPoint: .topLeading, endPoint: .bottomTrailing
                        )
                    } else if family != .systemSmall {
                        LinearGradient(
                            colors: [.black.opacity(0.06), .black.opacity(0.26)],
                            startPoint: .topLeading, endPoint: .bottomTrailing
                        )
                    } else {
                        LinearGradient(
                            colors: [.black.opacity(0.08), .clear, .black.opacity(0.72)],
                            startPoint: .top, endPoint: .bottom
                        )
                    }
                } else {
                    LinearGradient(
                        colors: [Color(red: 0.04, green: 0.52, blue: 1),
                                 Color(red: 0, green: 0.36, blue: 0.84),
                                 Color(red: 0.10, green: 0.16, blue: 0.55)],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    )
                    Image(systemName: "music.note")
                        .font(.system(size: geo.size.height * 0.85, weight: .bold))
                        .foregroundStyle(.white.opacity(0.14))
                        .rotationEffect(.degrees(-12))
                        .offset(x: geo.size.width * 0.30, y: geo.size.height * 0.10)
                    LinearGradient(
                        colors: [.clear, .black.opacity(0.28)],
                        startPoint: .top, endPoint: .bottom
                    )
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
        }
    }

    // MARK: - Playing

    private func small(_ snapshot: NowPlayingActivityShared.WidgetSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(snapshot.title)
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(.white)
                .lineLimit(2)
                .shadow(color: .black.opacity(0.35), radius: 4, y: 1)
            Text(snapshot.artist)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white.opacity(0.78))
                .lineLimit(1)
                .shadow(color: .black.opacity(0.35), radius: 4, y: 1)
                .padding(.top, 2)
            Spacer(minLength: 0)
        }
        .padding(contentPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .overlay(alignment: .center) { controls(snapshot, buttonSize: 26) }
    }

    private func medium(_ snapshot: NowPlayingActivityShared.WidgetSnapshot) -> some View {
        HStack(spacing: 16) {
            artworkCard(size: 128)
            VStack(alignment: .leading, spacing: 3) {
                Text(snapshot.title)
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(.white)
                    // One line when lyrics are showing, so the column
                    // (title/artist/lyric/controls) fits the medium height.
                    .lineLimit(entry.lyricLine == nil ? 2 : 1)
                    .shadow(color: .black.opacity(0.35), radius: 4, y: 1)
                    // Keep a long title clear of the quality capsule.
                    .padding(.trailing, snapshot.quality == nil ? 0 : 72)
                Text(snapshot.artist)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(1)
                if let lyricLine = entry.lyricLine {
                    // Rolling lyric: current line bright, next line dimmed.
                    // Takes the album row's place to keep the height.
                    VStack(alignment: .leading, spacing: 2) {
                        Text(lyricLine)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .shadow(color: .black.opacity(0.35), radius: 4, y: 1)
                    }
                    .padding(.top, 4)
                    .contentTransition(.opacity)
                } else if !snapshot.album.isEmpty {
                    HStack(spacing: 4) {
                        Image(systemName: "opticaldisc")
                            .font(.system(size: 11))
                        Text(snapshot.album)
                            .font(.system(size: 12))
                            .lineLimit(1)
                    }
                    .foregroundStyle(.white.opacity(0.62))
                    .padding(.top, 2)
                }
                controls(snapshot, buttonSize: 28)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 8)
            }
            Spacer(minLength: 0)
        }
        .overlay(alignment: .topTrailing) {
            if let quality = snapshot.quality {
                qualityCapsule(quality)
            }
        }
        .padding(contentPadding)
    }


    /// Large / extra large, Apple Music style: now-playing header
    /// (cover + 播放中 + title/artist + one lyric line + the three
    /// transport keys), then the recent list — 3 rows on large,
    /// 5 on extra large. Quality capsule top-right, like medium.
    private func large(_ snapshot: NowPlayingActivityShared.WidgetSnapshot) -> some View {
        recentList(snapshot, rows: 3, headerCover: 104, rowCover: 52,
                   titleSize: 21, keySize: 30, rowTitleSize: 16, rowSpacing: 8)
    }

    private func extraLarge(_ snapshot: NowPlayingActivityShared.WidgetSnapshot) -> some View {
        // Extra large is wide but no taller than large, so five rows
        // plus the header (with lyric + keys) need compact metrics.
        recentList(snapshot, rows: 5, headerCover: 84, rowCover: 32,
                   titleSize: 19, keySize: 24, rowTitleSize: 14, rowSpacing: 5)
    }

    private func extraLargePortrait(
        _ snapshot: NowPlayingActivityShared.WidgetSnapshot
    ) -> some View {
        // Tall iPhone size (iOS 27): same layout as large, but the
        // extra height fits five recent rows at full large metrics.
        recentList(snapshot, rows: 5, headerCover: 104, rowCover: 52,
                   titleSize: 21, keySize: 30, rowTitleSize: 16, rowSpacing: 10)
    }

    private func recentList(_ snapshot: NowPlayingActivityShared.WidgetSnapshot,
                            rows: Int, headerCover: CGFloat, rowCover: CGFloat,
                            titleSize: CGFloat, keySize: CGFloat,
                            rowTitleSize: CGFloat, rowSpacing: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                artworkCard(size: headerCover)
                VStack(alignment: .leading, spacing: 2) {
                    Text(snapshot.isPlaying ? "播放中" : "已暂停")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(1)
                        // Keep clear of the quality capsule.
                        .padding(.trailing, snapshot.quality == nil ? 0 : 64)
                    Text(snapshot.title)
                        .font(.system(size: titleSize, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .shadow(color: .black.opacity(0.35), radius: 4, y: 1)
                    Text(snapshot.artist)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.85))
                        .lineLimit(1)
                    if let lyricLine = entry.lyricLine {
                        Text(lyricLine)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .shadow(color: .black.opacity(0.35), radius: 4, y: 1)
                            .padding(.top, 3)
                            .contentTransition(.opacity)
                    } else if !snapshot.album.isEmpty {
                        HStack(spacing: 4) {
                            Image(systemName: "opticaldisc")
                                .font(.system(size: 11))
                            Text(snapshot.album)
                                .font(.system(size: 12))
                                .lineLimit(1)
                        }
                        .foregroundStyle(.white.opacity(0.62))
                        .padding(.top, 3)
                    }
                    controls(snapshot, buttonSize: keySize)
                        .padding(.top, 6)
                }
                Spacer(minLength: 0)
            }
            Divider()
                .overlay(.white.opacity(0.18))
                .padding(.vertical, 12)
            Text("最近播放")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85))
                .padding(.bottom, 8)
            let recent = Array((snapshot.recent ?? []).prefix(rows))
            if recent.isEmpty {
                Text("暂无最近播放")
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.55))
                Spacer(minLength: 0)
            } else {
                VStack(spacing: rowSpacing) {
                    ForEach(recent, id: \.trackID) { item in
                        recentRow(item, coverSize: rowCover, titleSize: rowTitleSize)
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(contentPadding)
        .overlay(alignment: .topTrailing) {
            if let quality = snapshot.quality {
                qualityCapsule(quality)
                    .padding(contentPadding)
            }
        }
    }

    /// One recent row: cover + title/artist + play circle. The whole
    /// row is the button (iOS 17 interactive widgets); on 16.2 it is
    /// display-only like the transport keys.
    @ViewBuilder
    private func recentRow(_ item: NowPlayingActivityShared.WidgetSnapshot.RecentItem,
                           coverSize: CGFloat, titleSize: CGFloat) -> some View {
        if #available(iOS 17.0, *) {
            Button(intent: PlayRecentTrackIntent(trackID: item.trackID)) {
                recentRowLabel(item, coverSize: coverSize, titleSize: titleSize)
            }
            .buttonStyle(.plain)
        } else {
            recentRowLabel(item, coverSize: coverSize, titleSize: titleSize)
        }
    }

    private func recentRowLabel(_ item: NowPlayingActivityShared.WidgetSnapshot.RecentItem,
                                coverSize: CGFloat, titleSize: CGFloat) -> some View {
        HStack(spacing: 12) {
            recentCover(item, size: coverSize)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.system(size: titleSize, weight: .medium))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(item.artist)
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.70))
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Image(systemName: "play.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(.white.opacity(0.18), in: Circle())
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func recentCover(_ item: NowPlayingActivityShared.WidgetSnapshot.RecentItem,
                             size: CGFloat) -> some View {
        Group {
            if let fileName = item.artworkFileName,
               let container = NowPlayingActivityShared.containerURL,
               let image = UIImage(contentsOfFile:
                    container.appendingPathComponent(fileName).path) {
                artworkView(image)
            } else {
                ZStack {
                    Color.white.opacity(0.18)
                    Image(systemName: "music.note")
                        .font(.system(size: size * 0.42, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(.white.opacity(0.20), lineWidth: 0.5)
        )
    }

    /// Served-quality capsule in the medium widget's top-right corner,
    /// styled like the in-app quality badge. Display only: taps fall
    /// through to the widget's open-app behaviour.
    private func qualityCapsule(_ quality: String) -> some View {
        HStack(spacing: 4) {
            if ["FLAC", "Hi-Res"].contains(quality)
                || quality.hasSuffix("臻音") || quality.hasSuffix("全景声")
                || quality.hasSuffix("母带") {
                Image(systemName: "waveform")
                    .font(.system(size: 9, weight: .semibold))
            }
            Text(quality)
                .lineLimit(1)
        }
        .font(.system(size: 10.5, weight: .medium))
        .foregroundStyle(.white.opacity(0.85))
        .padding(.horizontal, 7)
        .frame(height: 21)
        .background(Capsule().fill(.white.opacity(0.16)))
        .overlay { Capsule().strokeBorder(.white.opacity(0.28), lineWidth: 0.75) }
        .fixedSize(horizontal: true, vertical: false)
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func artworkCard(size: CGFloat) -> some View {
        Group {
            if let artwork {
                artworkView(artwork)
            } else {
                ZStack {
                    Color.white.opacity(0.18)
                    Image(systemName: "music.note")
                        .font(.system(size: size * 0.42, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(.white.opacity(0.25), lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(0.45), radius: 14, y: 6)
    }

    /// 上一曲 / 播放暂停 / 下一曲. Interactive buttons need iOS 17;
    /// on 16.2 the widget stays display-only.
    @ViewBuilder
    private func controls(_ snapshot: NowPlayingActivityShared.WidgetSnapshot,
                          buttonSize: CGFloat) -> some View {
        if #available(iOS 17.0, *) {
            HStack(spacing: 14) {
                Button(intent: PreviousTrackIntent()) {
                    controlLabel("backward.fill", size: buttonSize)
                }
                Button(intent: TogglePlaybackIntent()) {
                    controlLabel(snapshot.isPlaying ? "pause.fill" : "play.fill",
                                 size: buttonSize + 6)
                }
                Button(intent: NextTrackIntent()) {
                    controlLabel("forward.fill", size: buttonSize)
                }
            }
            .buttonStyle(.plain)
        }
    }

    private func controlLabel(_ systemName: String, size: CGFloat) -> some View {
        Image(systemName: systemName)
            .font(.system(size: size * 0.55, weight: .semibold))
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.4), radius: 4, y: 1)
            .frame(width: size, height: size)
            .contentShape(Circle())
    }

    private func statusPill(_ snapshot: NowPlayingActivityShared.WidgetSnapshot) -> some View {
        HStack(spacing: 5) {
            Image(systemName: snapshot.isPlaying ? "waveform" : "pause.fill")
                .font(.system(size: 11, weight: .bold))
            Text(snapshot.isPlaying ? "正在播放" : "已暂停")
                .font(.system(size: 11, weight: .semibold))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(.white.opacity(0.22), in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.28), lineWidth: 0.5))
    }

    // MARK: - Idle

    private var idleSmall: some View {
        VStack(alignment: .leading, spacing: 0) {
            noteBadge(size: 44)
            Spacer(minLength: 0)
            Text("Coda+")
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(.white)
            Text("暂无播放 · 点开听歌")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(0.78))
                .lineLimit(1)
                .padding(.top, 2)
            diagnosticText
        }
        .padding(contentPadding)
    }

    private var idleMedium: some View {
        HStack(spacing: 16) {
            noteBadge(size: 76)
            VStack(alignment: .leading, spacing: 3) {
                Text("Coda+")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(.white)
                Text("暂无播放")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                Text("点开选一首歌开始听")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.62))
                diagnosticText
            }
            Spacer(minLength: 0)
        }
        .padding(contentPadding)
    }


    private var idleLarge: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            noteBadge(size: 96)
            Text("Coda+")
                .font(.system(size: 26, weight: .bold))
                .foregroundStyle(.white)
                .padding(.top, 16)
            Text("暂无播放")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85))
                .padding(.top, 4)
            Text("点开选一首歌开始听")
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.62))
                .padding(.top, 2)
            diagnosticText
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(contentPadding)
    }


    private var idleExtraLarge: some View {
        HStack(spacing: 24) {
            noteBadge(size: 96)
            VStack(alignment: .leading, spacing: 4) {
                Text("Coda+")
                    .font(.system(size: 28, weight: .bold))
                    .foregroundStyle(.white)
                Text("暂无播放")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                Text("点开选一首歌开始听")
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.62))
                diagnosticText
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(contentPadding)
    }

    /// Tiny group diagnosis under the idle text; only present when
    /// the timeline provider could not read a snapshot.
    @ViewBuilder
    private var diagnosticText: some View {
        if let diagnostic = entry.diagnostic {
            Text(diagnostic)
                .font(.system(size: 9))
                .foregroundStyle(.white.opacity(0.55))
                .lineLimit(2)
                .truncationMode(.middle)
                .padding(.top, 4)
        }
    }

    private func noteBadge(size: CGFloat) -> some View {
        Image(systemName: "music.note")
            .font(.system(size: size * 0.46, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(.white.opacity(0.20),
                        in: RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                    .strokeBorder(.white.opacity(0.30), lineWidth: 0.5)
            )
            .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
    }
}

private extension View {
    /// Widget background that fills the whole widget including the
    /// system content-margin area. Plain `.background` only covers the
    /// inset content frame, leaving a black rim on iOS 17+.
    @ViewBuilder
    func widgetContainerBackground<Background: View>(
        @ViewBuilder _ background: () -> Background
    ) -> some View {
        if #available(iOS 17.0, *) {
            containerBackground(for: .widget) { background() }
        } else {
            self.background { background() }
        }
    }
}
