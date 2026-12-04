import Foundation

enum PlayerProperty: String {
    case pause
    case pausedForCache = "paused-for-cache"
    case timePos = "time-pos"
    case duration
    case demuxerCacheDuration = "demuxer-cache-duration"
    case videoParamsSigPeak = "video-params/sig-peak"
    /// Tracks added, removed or reselected (external subtitles, aid/sid changes).
    case trackList = "track-list"
    case chapterList = "chapter-list"
    case speed
    /// The subtitle text on screen (for "Sync by Line" on embedded tracks).
    case subText = "sub-text"
}
