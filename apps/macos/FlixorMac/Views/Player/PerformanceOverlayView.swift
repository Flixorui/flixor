//
//  PerformanceOverlayView.swift
//  FlixorMac
//
//  Performance statistics overlay for video playback
//  Based on plezy implementation
//

import SwiftUI

/// Places the stats overlay in the top-left corner. Observes only the stats model,
/// so a stats update redraws just this.
struct PerformanceOverlayContainer: View {
    @ObservedObject var model: PlaybackStatsModel

    var body: some View {
        if let stats = model.stats {
            VStack {
                HStack {
                    PerformanceOverlayView(stats: stats, nowPlaying: model.nowPlaying)
                        .padding(.leading, DS.Space.s20)
                        .padding(.top, DS.Space.s60)
                    Spacer()
                }
                Spacer()
            }
        }
    }
}

struct PerformanceOverlayView: View {
    let stats: PerformanceStats
    var nowPlaying = NowPlayingInfo()

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s12) {
            if !nowPlaying.lines.isEmpty {
                // The same lines as at the top of the player's settings menu.
                VStack(alignment: .leading, spacing: DS.Space.s6) {
                    SectionHeader(icon: "play.rectangle", title: "Now Playing")
                    ForEach(nowPlaying.lines) { StatRow(label: LocalizedStringKey($0.label), value: $0.value) }
                }
                .frame(maxWidth: 460, alignment: .leading)
            }
            measurements
        }
        .padding(DS.Space.s12)
        .background(Color.black.opacity(0.8))
        .clipShape(RoundedRectangle(cornerRadius: DS.Radius.r8))
    }

    private var measurements: some View {
        HStack(alignment: .top, spacing: DS.Space.s24) {
            // Left column
            VStack(alignment: .leading, spacing: DS.Space.s10) {
                // Video section
                SectionHeader(icon: "video", title: "Video")
                StatRow(label: "Codec", value: stats.videoCodec ?? String(localized: "N/A"))
                StatRow(label: "Resolution", value: stats.formattedResolution)
                StatRow(label: "FPS", value: stats.formattedFps)
                StatRow(label: "Bitrate", value: stats.formattedVideoBitrate)
                StatRow(label: "Decoder", value: stats.decoderType)

                Spacer().frame(height: 8)

                // Color section
                SectionHeader(icon: "paintpalette", title: "Color")
                StatRow(label: "Pixel Fmt", value: stats.pixelFormat ?? String(localized: "N/A"))
                if let hwFmt = stats.hwPixelFormat, hwFmt != stats.pixelFormat {
                    StatRow(label: "HW Fmt", value: hwFmt)
                }
                StatRow(label: "Matrix", value: stats.colorMatrix ?? String(localized: "N/A"))
                StatRow(label: "Primaries", value: stats.videoParamsPrimaries ?? String(localized: "N/A"))
                StatRow(label: "Transfer", value: stats.videoParamsGamma ?? String(localized: "N/A"))

                // HDR section (only if HDR metadata available)
                if stats.hasHdrMetadata {
                    Spacer().frame(height: 8)

                    SectionHeader(icon: "sun.max", title: "HDR")
                    if stats.maxLuma != nil {
                        StatRow(label: "Max Luma", value: stats.formattedMaxLuma)
                    }
                    if stats.minLuma != nil {
                        StatRow(label: "Min Luma", value: stats.formattedMinLuma)
                    }
                    if stats.maxCll != nil {
                        StatRow(label: "MaxCLL", value: stats.formattedMaxCll)
                    }
                    if stats.maxFall != nil {
                        StatRow(label: "MaxFALL", value: stats.formattedMaxFall)
                    }
                }
            }

            // Right column
            VStack(alignment: .leading, spacing: DS.Space.s10) {
                // Audio section
                SectionHeader(icon: "speaker.wave.2", title: "Audio")
                StatRow(label: "Codec", value: stats.audioCodec ?? String(localized: "N/A"))
                StatRow(label: "Sample Rate", value: stats.formattedSampleRate)
                StatRow(label: "Channels", value: stats.formattedAudioChannels)
                StatRow(label: "Bitrate", value: stats.formattedAudioBitrate)

                Spacer().frame(height: 8)

                // Performance section
                SectionHeader(icon: "speedometer", title: "Performance")
                StatRow(label: "Render FPS", value: stats.formattedEstimatedFps)
                StatRow(label: "Display FPS", value: stats.formattedDisplayFps)
                StatRow(label: "A/V Sync", value: stats.formattedAvsync)
                StatRow(label: "Dropped", value: stats.formattedDroppedFrames)

                Spacer().frame(height: 8)

                // Buffer section
                SectionHeader(icon: "externaldrive", title: "Buffer")
                StatRow(label: "Duration", value: stats.formattedCacheDuration)
                StatRow(label: "Cache Used", value: stats.formattedCacheUsed)
                StatRow(label: "Speed", value: stats.formattedCacheSpeed)

                Spacer().frame(height: 8)

                // App section
                SectionHeader(icon: "app", title: "App")
                StatRow(label: "Memory", value: stats.formattedAppMemory)
                if let uiFps = stats.uiFps {
                    StatRow(label: "UI FPS", value: String(format: "%.1f", uiFps))
                }
            }
        }
    }
}

private struct SectionHeader: View {
    let icon: String
    let title: LocalizedStringKey

    var body: some View {
        HStack(spacing: DS.Space.s4) {
            Image(systemName: icon)
                .font(.flixor(.micro))
                .foregroundStyle(.white.opacity(0.7))
            Text(title)
                .font(.flixor(.caption, weight: .semibold))
                .foregroundStyle(.white)
        }
    }
}

private struct StatRow: View {
    let label: LocalizedStringKey
    let value: String

    var body: some View {
        HStack(spacing: DS.Space.s8) {
            (Text(label) + Text(verbatim: ":"))
                .font(.flixor(.micro))
                .foregroundStyle(.white.opacity(0.6))

            Text(value)
                .font(.flixor(.micro, weight: .medium, design: .monospaced))
                .foregroundStyle(.white)
                .lineLimit(1)
        }
    }
}

#Preview {
    PerformanceOverlayView(stats: PerformanceStats(
        videoCodec: "hevc",
        videoFormat: "p010le",
        videoWidth: 3840,
        videoHeight: 2160,
        videoFps: 23.976,
        videoBitrate: 45_000_000,
        hwdecCurrent: "videotoolbox",
        pixelFormat: "p010le",
        hwPixelFormat: "videotoolbox_vld",
        colorMatrix: "bt.2020-ncl",
        videoParamsPrimaries: "bt.2020",
        videoParamsGamma: "dolbyvision",
        sigPeak: 10.0,
        maxLuma: 1000,
        minLuma: 0.0001,
        maxCll: 1000,
        maxFall: 400,
        audioCodec: "eac3",
        audioChannels: 6,
        audioSampleRate: 48000,
        audioBitrate: 640_000,
        decoderFrameDropCount: 0,
        frameDropCount: 0,
        avsync: 0.001,
        estimatedVfFps: 23.98,
        displayFps: 60.0,
        cacheUsed: 50_000_000,
        cacheSpeed: 5_000_000,
        demuxerCacheDuration: 30.5,
        appMemoryBytes: 256_000_000,
        uiFps: 60.0
    ))
    .padding()
    .background(Color.gray)
}
