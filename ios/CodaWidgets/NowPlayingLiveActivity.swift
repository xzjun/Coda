import ActivityKit
import SwiftUI
import UIKit
import WidgetKit

/// Apple Music-style Now Playing Live Activity: cover + waveform in the
/// compact island, song/artist expanded, banner on the lock screen.
struct NowPlayingLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: NowPlayingActivityAttributes.self) { context in
            LockScreenView(state: context.state)
                .activityBackgroundTint(Color.black.opacity(0.72))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    ArtworkView(fileName: context.state.artworkFileName, size: 52)
                        .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    WaveformView(isPlaying: context.state.isPlaying)
                        .padding(.trailing, 6)
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(context.state.title)
                            .font(.headline)
                            .lineLimit(1)
                        Text(context.state.artist)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    ProgressView(state: context.state)
                        .padding(.horizontal, 4)
                }
            } compactLeading: {
                ArtworkView(fileName: context.state.artworkFileName, size: 24)
            } compactTrailing: {
                WaveformView(isPlaying: context.state.isPlaying)
            } minimal: {
                ArtworkView(fileName: context.state.artworkFileName, size: 24)
            }
            .keylineTint(Color(red: 0.04, green: 0.52, blue: 1))
        }
    }
}

private struct LockScreenView: View {
    let state: NowPlayingActivityAttributes.ContentState

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                ArtworkView(fileName: state.artworkFileName, size: 56)
                VStack(alignment: .leading, spacing: 3) {
                    Text(state.title)
                        .font(.headline)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(state.artist)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.7))
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                WaveformView(isPlaying: state.isPlaying)
            }
            ProgressView(state: state)
        }
        .padding(14)
    }
}

private struct ArtworkView: View {
    let fileName: String?
    let size: CGFloat

    var body: some View {
        Group {
            if let image = artworkImage {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    Color(red: 0.04, green: 0.52, blue: 1)
                    Image(systemName: "music.note")
                        .font(.system(size: size * 0.45, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
    }

    private var artworkImage: UIImage? {
        guard let fileName, let container = NowPlayingActivityShared.containerURL else { return nil }
        return UIImage(contentsOfFile: container.appendingPathComponent(fileName).path)
    }
}

private struct WaveformView: View {
    let isPlaying: Bool

    var body: some View {
        Image(systemName: isPlaying ? "waveform" : "pause.fill")
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(Color(red: 0.04, green: 0.52, blue: 1))
    }
}

private struct ProgressView: View {
    let state: NowPlayingActivityAttributes.ContentState

    var body: some View {
        if state.duration > 0 {
            if state.isPlaying {
                let start = state.updatedAt.addingTimeInterval(-state.elapsed)
                let end = start.addingTimeInterval(state.duration)
                SwiftUI.ProgressView(timerInterval: start...end, countsDown: false) {
                    EmptyView()
                } currentValueLabel: {
                    EmptyView()
                }
                .progressViewStyle(.linear)
                .tint(Color(red: 0.04, green: 0.52, blue: 1))
            } else {
                SwiftUI.ProgressView(value: min(state.elapsed, state.duration), total: state.duration)
                    .progressViewStyle(.linear)
                    .tint(Color(red: 0.04, green: 0.52, blue: 1))
            }
        }
    }
}
