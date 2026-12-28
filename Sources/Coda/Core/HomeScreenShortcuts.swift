#if os(iOS)
import Combine
import UIKit

/// Home Screen quick actions (long-press the app icon), Apple Music style:
/// 播放最近音乐 / 播放喜爱歌曲 / 搜索.
///
/// 播放喜爱歌曲 and 搜索 are static items in Info.plist
/// (`UIApplicationShortcutItems`), so they exist before the first launch.
/// 播放最近音乐 is the one dynamic item: its subtitle names the most recent
/// song, so it is (re)installed through `UIApplication.shortcutItems`
/// whenever the local history changes. Dynamic items never replace static
/// ones and are shown after them, which is why the recent item cannot also
/// be static — a static copy would keep a stale, subtitle-less duplicate in
/// the menu.
///
/// The app target's delegate forwards taps here (`handle(type:)`); the
/// window that owns navigation (iPhone `IOSMainWindow`, iPad `MainWindow`)
/// observes `request` and performs the tab switch, while playback itself is
/// done here through the existing player/history APIs.
@MainActor
final class HomeScreenShortcutCenter: ObservableObject {
    static let shared = HomeScreenShortcutCenter()

    enum Action: Equatable {
        case playRecent
        case playLiked
        case search
    }

    /// One tap. The sequence makes a repeated tap on the same item a new
    /// value, so observers fire again.
    struct Request: Equatable {
        let action: Action
        let sequence: Int
    }

    @Published private(set) var request: Request?
    /// Set when the 搜索 quick action wants the keyboard up. Unlike tapping
    /// the 搜索 tab (which deliberately does not auto-focus, so the category
    /// cards stay visible), a quick-action tap is an explicit "let me type".
    /// Consumed once by the dedicated search page.
    @Published private(set) var pendingSearchFocus = false
    private var sequence = 0
    private var historySubscription: AnyCancellable?

    private init() {}

    // MARK: - Entry points for the app delegate

    /// A quick action was tapped, warm or as the cold-launch reason.
    /// Returns false for an unknown type so the delegate can pass it on.
    @discardableResult
    nonisolated static func handle(type: String) -> Bool {
        guard let action = Action(shortcutType: type) else { return false }
        Task { @MainActor in shared.enqueue(action) }
        return true
    }

    /// Installs the dynamic 播放最近音乐 item and keeps its subtitle current.
    /// Safe to call on every launch; the history subscription is set up once.
    nonisolated static func start() {
        Task { @MainActor in shared.startObservingHistory() }
    }

    private func enqueue(_ action: Action) {
        sequence += 1
        request = Request(action: action, sequence: sequence)
    }

    /// The observing window calls this once it has acted, so a later
    /// re-render (or the other window mounting) does not replay the tap.
    func consume(_ request: Request) {
        if self.request == request { self.request = nil }
    }

    func requestSearchFocus() { pendingSearchFocus = true }

    /// True exactly once per `requestSearchFocus()`.
    func consumeSearchFocus() -> Bool {
        guard pendingSearchFocus else { return false }
        pendingSearchFocus = false
        return true
    }

    // MARK: - Dynamic item

    private func startObservingHistory() {
        guard historySubscription == nil else { return }
        historySubscription = LocalPlaybackHistory.shared.$records
            .sink { [weak self] _ in self?.refreshDynamicItem() }
        Task {
            await LocalPlaybackHistory.shared.load()
            refreshDynamicItem()
        }
    }

    private func refreshDynamicItem() {
        let recent = LocalPlaybackHistory.shared.records.first?.song
        let subtitle = recent.map { "\($0.artistNames) – \($0.name)" }
        UIApplication.shared.shortcutItems = [
            UIApplicationShortcutItem(
                type: Action.playRecent.shortcutType,
                localizedTitle: String(localized: "播放最近音乐"),
                localizedSubtitle: subtitle,
                icon: UIApplicationShortcutIcon(systemImageName: "play.circle"),
                userInfo: nil
            ),
            UIApplicationShortcutItem(
                type: Action.playLiked.shortcutType,
                localizedTitle: String(localized: "播放喜爱歌曲"),
                localizedSubtitle: nil,
                icon: UIApplicationShortcutIcon(systemImageName: "star"),
                userInfo: nil
            ),
            UIApplicationShortcutItem(
                type: Action.search.shortcutType,
                localizedTitle: String(localized: "搜索"),
                localizedSubtitle: nil,
                icon: UIApplicationShortcutIcon(systemImageName: "magnifyingglass"),
                userInfo: nil
            )
        ]
    }

    // MARK: - Playback

    /// Plays the local history newest-first, the same queue the home
    /// 最近播放 shelf and the recents page play.
    func playRecent() {
        Task {
            await LocalPlaybackHistory.shared.load()
            let tracks = LocalPlaybackHistory.shared.tracks
            guard !tracks.isEmpty else {
                ToastCenter.shared.show(String(localized: "暂无最近播放"))
                return
            }
            PlayerService.shared.play(tracks: tracks, source: .none, context: .recents)
        }
    }

    /// Plays every platform's liked songs merged, as `LikedSongsView`'s
    /// play button does. The window navigates to the liked page at once;
    /// this waits briefly for accounts/libraries on a cold launch, then
    /// starts playback. No liked songs (or no account) leaves the page's
    /// own empty/login state to explain itself.
    func playLiked() {
        Task {
            var lists = likedLists()
            // Cold launch: bootstrap and the other platforms' libraries may
            // still be loading when the tap arrives.
            for _ in 0..<25 where lists.isEmpty {
                try? await Task.sleep(nanoseconds: 200_000_000)
                lists = likedLists()
            }
            guard !lists.isEmpty else { return }

            let contents = lists.map { PlaylistContent(playlistID: $0.id) }
            await withTaskGroup(of: Void.self) { group in
                for (summary, content) in zip(lists, contents) {
                    group.addTask { @MainActor in await content.load(summary: summary) }
                }
            }
            let tracks = Self.merge(contents.map(\.orderedTracks))
            guard !tracks.isEmpty else { return }
            if lists.count == 1, let summary = lists.first {
                PlayerService.shared.play(
                    tracks: tracks,
                    source: .playlist(summary.id),
                    context: .playlist(id: summary.id, name: summary.name)
                )
            } else {
                PlayerService.shared.play(tracks: tracks, source: .none)
            }
        }
    }

    private func likedLists() -> [PlaylistSummary] {
        AggregateMode.shared.providers.compactMap { AggregateMode.shared.likedPlaylist(of: $0) }
    }

    /// Each platform lists its latest likes first, so the lists are taken
    /// side by side (same merge as `LikedSongsView`).
    private static func merge(_ lists: [[Track]]) -> [Track] {
        var seen = Set<Int>()
        var merged: [Track] = []
        for rank in 0..<(lists.map(\.count).max() ?? 0) {
            for list in lists where rank < list.count {
                if seen.insert(list[rank].id).inserted { merged.append(list[rank]) }
            }
        }
        return merged
    }
}

extension HomeScreenShortcutCenter.Action {
    /// Must match `UIApplicationShortcutItemType` in Info.plist for the
    /// static items.
    var shortcutType: String {
        switch self {
        case .playRecent: return "wow.caicai.coda.shortcut.playRecent"
        case .playLiked: return "wow.caicai.coda.shortcut.playLiked"
        case .search: return "wow.caicai.coda.shortcut.search"
        }
    }

    init?(shortcutType: String) {
        switch shortcutType {
        case "wow.caicai.coda.shortcut.playRecent": self = .playRecent
        case "wow.caicai.coda.shortcut.playLiked": self = .playLiked
        case "wow.caicai.coda.shortcut.search": self = .search
        default: return nil
        }
    }
}

/// The public face for the app target, like `CarPlayConnector`: the delegate
/// forwards quick-action taps and launch into CodaCore and owns no logic.
public enum HomeScreenShortcuts {
    /// Call once at launch: installs the dynamic 播放最近音乐 item and keeps
    /// its subtitle following the local history.
    public static func start() {
        HomeScreenShortcutCenter.start()
    }

    /// A quick action was tapped. Returns false for an unknown type.
    @discardableResult
    public static func handle(type: String) -> Bool {
        HomeScreenShortcutCenter.handle(type: type)
    }
}
#endif
