import Foundation

/// Options mpv needs before it is initialised.
struct PlayerOptions {
    var subtitleScale: Int = 100
    /// VideoToolbox decoding (the Mac's "Hardware Decoding", key mpvHardwareDecoding).
    var hardwareDecoding = true
    /// Demuxer cache in MB (the Mac's "Buffer Size", key mpvBufferSize).
    var cacheMegabytes = 128
}
