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
        .description("显示当前歌曲封面、歌名和歌手")
        .supportedFamilies([.systemSmall, .systemMedium])
    }

    struct Entry: TimelineEntry {
        let date: Date
        let snapshot: NowPlayingActivityShared.WidgetSnapshot?
    }

    struct Provider: TimelineProvider {
        func placeholder(in context: Context) -> Entry {
            Entry(date: Date(), snapshot: nil)
        }

        func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
            completion(Entry(date: Date(), snapshot: NowPlayingActivityShared.readWidgetSnapshot()))
        }

        func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
            let entry = Entry(date: Date(), snapshot: NowPlayingActivityShared.readWidgetSnapshot())
            // The app reloads timelines on track/play-state changes; the
            // hourly refresh is only a safety net.
            let next = Date().addingTimeInterval(3600)
            completion(Timeline(entries: [entry], policy: .after(next)))
        }
    }
}

private struct NowPlayingWidgetView: View {
    let entry: NowPlayingWidget.Entry
    @Environment(\.widgetFamily) private var family

    private var snapshot: NowPlayingActivityShared.WidgetSnapshot? { entry.snapshot }
    private var artwork: UIImage? {
        guard let fileName = snapshot?.artworkFileName,
              let container = NowPlayingActivityShared.containerURL else { return nil }
        return UIImage(contentsOfFile: container.appendingPathComponent(fileName).path)
    }

    var body: some View {
        Group {
            if let snapshot {
                if family == .systemMedium {
                    medium(snapshot)
                } else {
                    small(snapshot)
                }
            } else if family == .systemMedium {
                idleMedium
            } else {
                idleSmall
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .widgetBackground { background }
    }

    // MARK: - Backgrounds

    /// Small: sharp artwork full-bleed with a bottom gradient for the text.
    /// Medium: the same artwork blurred and darkened behind the info column.
    /// No artwork / idle: accent gradient with a note watermark.
    @ViewBuilder
    private var background: some View {
        GeometryReader { geo in
            ZStack {
                if let artwork {
                    Image(uiImage: artwork)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .blur(radius: family == .systemMedium ? 28 : 0)
                        .scaleEffect(family == .systemMedium ? 1.25 : 1)
                        .clipped()
                    if family == .systemMedium {
                        LinearGradient(
                            colors: [.black.opacity(0.35), .black.opacity(0.62)],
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
            statusPill(snapshot)
            Spacer(minLength: 0)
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
            controls(snapshot, buttonSize: 26)
                .frame(maxWidth: .infinity)
                .padding(.top, 8)
        }
        .padding(14)
    }

    private func medium(_ snapshot: NowPlayingActivityShared.WidgetSnapshot) -> some View {
        HStack(spacing: 16) {
            artworkCard(size: 104)
            VStack(alignment: .leading, spacing: 3) {
                statusPill(snapshot)
                    .padding(.bottom, 6)
                Text(snapshot.title)
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .shadow(color: .black.opacity(0.35), radius: 4, y: 1)
                Text(snapshot.artist)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(1)
                if !snapshot.album.isEmpty {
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
                    .padding(.top, 8)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
    }

    @ViewBuilder
    private func artworkCard(size: CGFloat) -> some View {
        Group {
            if let artwork {
                Image(uiImage: artwork)
                    .resizable()
                    .scaledToFill()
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
            .font(.system(size: size * 0.42, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(.white.opacity(0.22), in: Circle())
            .overlay(Circle().strokeBorder(.white.opacity(0.28), lineWidth: 0.5))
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
        }
        .padding(14)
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
            }
            Spacer(minLength: 0)
        }
        .padding(14)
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
    @ViewBuilder
    func widgetBackground<Background: View>(@ViewBuilder _ background: () -> Background) -> some View {
        if #available(iOS 17.0, *) {
            containerBackground(for: .widget) { background() }
        } else {
            self.background(background())
        }
    }
}
