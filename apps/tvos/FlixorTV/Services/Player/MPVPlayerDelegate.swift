import Foundation

@MainActor
protocol MPVPlayerDelegate: AnyObject {
    func propertyChange(mpv: OpaquePointer, property: PlayerProperty, data: Any?)
    func fileLoaded()
    func playbackEnded()
    /// mpv gave up on the file (MPV_END_FILE_REASON_ERROR), e.g. a 403 or a dead link.
    func playbackFailed(_ message: String)
}
