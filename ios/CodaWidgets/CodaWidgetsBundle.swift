import SwiftUI
import WidgetKit

@main
struct CodaWidgetsBundle: WidgetBundle {
    var body: some Widget {
        NowPlayingLiveActivity()
        NowPlayingWidget()
    }
}
