import SwiftUI
import UIKit
import WidgetKit

/// Home-screen Now Playing widget. Data comes from the App Group snapshot
/// the app writes on every Now Playing push (see NowPlayingManager).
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

    var body: some View {
        Group {
            if let snapshot = entry.snapshot {
                playing(snapshot)
            } else {
                idle
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .padding(14)
        .widgetBackground()
    }

    @ViewBuilder
    private func playing(_ snapshot: NowPlayingActivityShared.WidgetSnapshot) -> some View {
        if family == .systemMedium {
            HStack(spacing: 14) {
                artwork(snapshot, size: 96)
                VStack(alignment: .leading, spacing: 4) {
                    Text(snapshot.title)
                        .font(.headline)
                        .lineLimit(2)
                    Text(snapshot.artist)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    status(snapshot)
                }
                Spacer(minLength: 0)
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                artwork(snapshot, size: 56)
                VStack(alignment: .leading, spacing: 2) {
                    Text(snapshot.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text(snapshot.artist)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                status(snapshot)
            }
        }
    }

    private var idle: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                Color(red: 0.04, green: 0.52, blue: 1)
                Image(systemName: "music.note")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .frame(width: 56, height: 56)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            Text("Coda+")
                .font(.headline)
            Text("暂无播放")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
    }

    private func status(_ snapshot: NowPlayingActivityShared.WidgetSnapshot) -> some View {
        Image(systemName: snapshot.isPlaying ? "waveform" : "pause.fill")
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(Color(red: 0.04, green: 0.52, blue: 1))
    }

    @ViewBuilder
    private func artwork(_ snapshot: NowPlayingActivityShared.WidgetSnapshot, size: CGFloat) -> some View {
        if let image = artworkImage(snapshot) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.18, style: .continuous))
        } else {
            ZStack {
                Color(red: 0.04, green: 0.52, blue: 1)
                Image(systemName: "music.note")
                    .font(.system(size: size * 0.45, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.18, style: .continuous))
        }
    }

    private func artworkImage(_ snapshot: NowPlayingActivityShared.WidgetSnapshot) -> UIImage? {
        guard let fileName = snapshot.artworkFileName,
              let container = NowPlayingActivityShared.containerURL else { return nil }
        return UIImage(contentsOfFile: container.appendingPathComponent(fileName).path)
    }
}

private extension View {
    @ViewBuilder
    func widgetBackground() -> some View {
        if #available(iOS 17.0, *) {
            containerBackground(for: .widget) { Color(.systemBackground) }
        } else {
            background(Color(.systemBackground))
        }
    }
}
