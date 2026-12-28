// Diagnostic build: the three widget AudioPlaybackIntents
// (PreviousTrackIntent / TogglePlaybackIntent / NextTrackIntent) are
// removed and the widget is display-only, to isolate whether AppIntents
// metadata is what crashes SpringBoard when the widget is added.
// This file intentionally declares nothing; it stays in both targets'
// Sources so restoring the intents is a content-only change.
