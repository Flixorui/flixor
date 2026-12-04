import Foundation

enum MPVProperty {
    static let videoParamsSigPeak = PlayerProperty.videoParamsSigPeak.rawValue
    static let pause = PlayerProperty.pause.rawValue
    static let pausedForCache = PlayerProperty.pausedForCache.rawValue
    static let timePos = PlayerProperty.timePos.rawValue
    static let duration = PlayerProperty.duration.rawValue
    static let demuxerCacheDuration = PlayerProperty.demuxerCacheDuration.rawValue
    static let trackList = PlayerProperty.trackList.rawValue
    static let chapterList = PlayerProperty.chapterList.rawValue
    static let speed = PlayerProperty.speed.rawValue
    static let subText = PlayerProperty.subText.rawValue
}
