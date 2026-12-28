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
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge])
        // Artwork bleeds to the widget's rounded corners (Apple Music
        // style); content insets itself via `contentPadding` instead of
        // the system content margins.
        .contentMarginsDisabled()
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

    /// Loaded once in init. A computed property here re-read and
    /// re-decoded the JPEG on every access (background, card, every
    /// render pass), spiking the extension's small memory budget.
    private let artwork: UIImage?
    /// List-row covers by trackID (recent + upcoming), loaded once in
    /// init for the same reason as `artwork`.
    private let recentArtwork: [Int: UIImage]

    init(entry: NowPlayingWidget.Entry) {
        self.entry = entry
        let container = NowPlayingActivityShared.containerURL
        if let fileName = entry.snapshot?.artworkFileName, let container {
            artwork = UIImage(contentsOfFile:
                container.appendingPathComponent(fileName).path)
        } else {
            artwork = nil
        }
        var covers: [Int: UIImage] = [:]
        if let container {
            for item in (entry.snapshot?.recent ?? [])
                + (entry.snapshot?.upcoming ?? []) {
                guard covers[item.trackID] == nil,
                      let fileName = item.artworkFileName,
                      let image = UIImage(contentsOfFile:
                        container.appendingPathComponent(fileName).path)
                else { continue }
                covers[item.trackID] = image
            }
        }
        recentArtwork = covers
    }

    private var snapshot: NowPlayingActivityShared.WidgetSnapshot? { entry.snapshot }

    /// `.contentMarginsDisabled()` removes the system insets so the
    /// artwork can bleed to the corners; content pads itself instead.
    private var contentPadding: CGFloat { 16 }

    var body: some View {
        Group {
            if let snapshot {
                switch family {
                case .systemMedium:
                    medium(snapshot)
                case .systemLarge:
                    large(snapshot, itemCount: 3, columns: 1, compact: false)
                case .systemExtraLarge:
                    extraLarge(snapshot)
                default:
                    small(snapshot)
                }
            } else {
                switch family {
                case .systemMedium:
                    idleMedium
                case .systemLarge, .systemExtraLarge:
                    idleLarge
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
        ZStack {
            Color.black
            if let artwork {
                artworkView(artwork)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                    // Small cover bleeds slightly past the edges so no
                    // hairline border shows at the rounded corners.
                    .scaleEffect(family == .systemSmall ? 1.15 : 1)
                    .blur(radius: family == .systemSmall ? 0 : 24, opaque: true)
                if family == .systemLarge || family == .systemExtraLarge {
                    // Deeper scrim so the recent list stays readable
                    // over bright artwork.
                    LinearGradient(
                        colors: [.black.opacity(0.38), .black.opacity(0.58)],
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
                    .font(.system(size: 220, weight: .bold))
                    .foregroundStyle(.white.opacity(0.14))
                    .rotationEffect(.degrees(-12))
                    .offset(x: 90, y: 30)
                LinearGradient(
                    colors: [.clear, .black.opacity(0.28)],
                    startPoint: .top, endPoint: .bottom
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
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
        mediumHeader(snapshot, coverSize: 128, buttonSize: 28)
            .padding(contentPadding)
    }

    /// The medium layout, shared verbatim as the large/extra-large
    /// header: big cover left, title/artist/lyric/three keys right,
    /// quality capsule top-right. Large is just this with a recent
    /// list underneath.
    private func mediumHeader(_ snapshot: NowPlayingActivityShared.WidgetSnapshot,
                              coverSize: CGFloat, buttonSize: CGFloat) -> some View {
        HStack(spacing: 16) {
            artworkCard(size: coverSize)
            VStack(alignment: .leading, spacing: 3) {
                Text(snapshot.title)
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(.white)
                    // One line when lyrics are showing, so the column
                    // (title/artist/lyric/controls) fits the height.
                    .lineLimit(entry.lyricLine == nil ? 2 : 1)
                    .shadow(color: .black.opacity(0.35), radius: 4, y: 1)
                    // Keep a long title clear of the quality capsule.
                    .padding(.trailing, snapshot.quality == nil ? 0 : 72)
                Text(snapshot.artist)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(1)
                if let lyricLine = entry.lyricLine {
                    Text(lyricLine)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .shadow(color: .black.opacity(0.35), radius: 4, y: 1)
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
                controls(snapshot, buttonSize: buttonSize)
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
    }

    /// Large = the medium layout with a 最近播放 list (3 rows)
    /// underneath. Rows play that song.
    private func large(_ snapshot: NowPlayingActivityShared.WidgetSnapshot,
                       itemCount: Int, columns: Int, compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            mediumHeader(snapshot,
                         coverSize: compact ? 112 : 128,
                         buttonSize: compact ? 26 : 28)
            Text("最近播放")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(.white.opacity(0.9))
                .padding(.top, compact ? 10 : 14)
                .padding(.bottom, 4)
            recentList(snapshot, itemCount: itemCount, columns: columns, compact: compact)
            Spacer(minLength: 0)
        }
        .padding(contentPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// Extra-large (iPad landscape, same height as large but much
    /// wider) splits left/right: the medium playing card on the
    /// left half, the upcoming queue （即将播放， next song first)
    /// on the right. Rows jump the queue to that song.
    private func extraLarge(_ snapshot: NowPlayingActivityShared.WidgetSnapshot) -> some View {
        HStack(alignment: .center, spacing: 20) {
            mediumHeader(snapshot, coverSize: 128, buttonSize: 28)
                .frame(maxWidth: .infinity, alignment: .leading)
            Rectangle()
                .fill(.white.opacity(0.18))
                .frame(width: 1)
                .frame(maxHeight: .infinity)
            VStack(alignment: .leading, spacing: 0) {
                Spacer(minLength: 0)
                Text("即将播放")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(.bottom, 4)
                upcomingList(snapshot)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
        .padding(contentPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func upcomingList(_ snapshot: NowPlayingActivityShared.WidgetSnapshot) -> some View {
        // The queue can repeat a song, so rows are identified by
        // position, not trackID — and the tap intent carries both,
        // so the occurrence tapped is the one that plays.
        let rows = Array((snapshot.upcoming ?? []).prefix(5))
        if rows.isEmpty {
            Text("暂无即将播放")
                .font(.system(size: 13))
                .foregroundStyle(.white.opacity(0.6))
                .padding(.top, 6)
        } else {
            VStack(spacing: 2) {
                ForEach(Array(rows.enumerated()), id: \.offset) { index, item in
                    Button(intent: PlayUpcomingTrackIntent(index: index,
                                                           trackID: item.trackID)) {
                        rowLabel(item, compact: true)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder
    private func recentList(_ snapshot: NowPlayingActivityShared.WidgetSnapshot,
                            itemCount: Int, columns: Int, compact: Bool) -> some View {
        // History can repeat a song; duplicate ForEach IDs are a SwiftUI
        // runtime fault, so dedupe by trackID before taking the rows.
        // (No mutated captured var — that doesn't belong in a ViewBuilder.)
        let all = snapshot.recent ?? []
        let rows = all.enumerated()
            .filter { index, item in
                all.firstIndex(where: { $0.trackID == item.trackID }) == index
            }
            .map(\.element)
        if rows.isEmpty {
            Text("暂无最近播放")
                .font(.system(size: 13))
                .foregroundStyle(.white.opacity(0.6))
                .padding(.top, 6)
        } else if columns > 1 {
            // Extra-large: two columns, filled left-to-right so the
            // newest songs read across the top row first. A missing
            // last item leaves its cell empty, keeping rows aligned.
            let items = Array(rows.prefix(itemCount))
            VStack(spacing: 2) {
                ForEach(Array(stride(from: 0, to: items.count, by: columns)),
                        id: \.self) { start in
                    HStack(alignment: .top, spacing: 28) {
                        ForEach(0..<columns, id: \.self) { column in
                            if start + column < items.count {
                                recentRow(items[start + column], compact: compact)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            } else {
                                Color.clear
                                    .frame(maxWidth: .infinity)
                            }
                        }
                    }
                }
            }
        } else {
            VStack(spacing: 2) {
                ForEach(Array(rows.prefix(itemCount)), id: \.trackID) { item in
                    recentRow(item, compact: compact)
                }
            }
        }
    }

    private func recentRow(_ item: NowPlayingActivityShared.WidgetSnapshot.RecentItem,
                           compact: Bool) -> some View {
        Button(intent: PlayRecentTrackIntent(trackID: item.trackID)) {
            rowLabel(item, compact: compact)
        }
        .buttonStyle(.plain)
    }

    /// One list row （最近播放 / 即将播放 share it): cover, title/artist,
    /// play circle, whole row tappable via the caller's intent button.
    /// Compact rows run a little smaller to fit five in the
    /// extra-large column.
    private func rowLabel(_ item: NowPlayingActivityShared.WidgetSnapshot.RecentItem,
                          compact: Bool) -> some View {
        let cover: CGFloat = compact ? 40 : 44
        return HStack(spacing: 12) {
                Group {
                    if let image = recentArtwork[item.trackID] {
                        artworkView(image)
                    } else {
                        ZStack {
                            Color.white.opacity(0.18)
                            Image(systemName: "music.note")
                                .font(.system(size: cover * 0.42, weight: .semibold))
                                .foregroundStyle(.white)
                        }
                    }
                }
                .frame(width: cover, height: cover)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(.white.opacity(0.25), lineWidth: 0.5)
                )
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title)
                        .font(.system(size: compact ? 14 : 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(item.artist)
                        .font(.system(size: compact ? 12 : 13))
                        .foregroundStyle(.white.opacity(0.7))
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Image(systemName: "play.circle.fill")
                    .font(.system(size: compact ? 22 : 26))
                    .foregroundStyle(.white.opacity(0.85))
                    .shadow(color: .black.opacity(0.35), radius: 4, y: 1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 3)
        .contentShape(Rectangle())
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

    /// 上一曲 / 播放暂停 / 下一曲 interactive keys. Plain white icons, no
    /// circle background and no glassEffect — the system swallows
    /// glassEffect inside the widget extension, so the keys vanished.
    private func controls(_ snapshot: NowPlayingActivityShared.WidgetSnapshot,
                          buttonSize: CGFloat) -> some View {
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
            noteBadge(size: 84)
            Text("Coda+")
                .font(.system(size: 24, weight: .bold))
                .foregroundStyle(.white)
                .padding(.top, 14)
            Text("暂无播放 · 点开听歌")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white.opacity(0.78))
                .padding(.top, 3)
            diagnosticText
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

extension View {
    /// `containerBackground(for: .widget)` fills the whole widget
    /// including where the system content margins would be — a plain
    /// `.background` only covers inside the margins and leaves a ring
    /// of system container colour around the artwork. The widget
    /// target deploys to iOS 17, so the fallback is only belt-and-braces.
    @ViewBuilder
    func widgetContainerBackground<Content: View>(
        @ViewBuilder content: () -> Content
    ) -> some View {
        if #available(iOS 17.0, *) {
            containerBackground(for: .widget) { content() }
        } else {
            background { content() }
        }
    }
}
