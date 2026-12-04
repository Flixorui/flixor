//
//  StageTrailerPlayer.swift
//  FlixorTV
//
//  Plays a trailer natively with AVPlayer: muted on the Home stage after focus
//  rests on a title, and full screen with sound from Details.
//
//  The stream comes from `YouTubeStreamExtractor`, shared with the Mac app. It
//  returns either an HLS master rewritten so the best H.264 variant is listed
//  first (served to AVPlayer through `StageTrailerHLSLoader`), or a single
//  progressive file.
//

import AVFoundation
import Combine
import FlixorKit
import SwiftUI

@MainActor
final class StageTrailerPlayer: ObservableObject {
    enum Phase: Equatable {
        case idle
        case loading
        /// Frames are on screen.
        case playing
        case failed
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var player: AVPlayer?
    @Published var isMuted = true {
        didSet { player?.isMuted = isMuted }
    }
    @Published private(set) var isPaused = false
    /// Seconds, published a few times a second while `tracksTime` is on.
    @Published private(set) var currentTime: Double = 0
    @Published private(set) var duration: Double = 0
    /// Full-screen playback wants a progress bar; the muted stage preview does not.
    var tracksTime = false
    private var timeObserver: Any?
    /// Zoom that crops black bars baked into the video (1 = none), for surfaces
    /// that fill their frame: the Home stage and the Details hero.
    @Published private(set) var letterboxZoom: CGFloat = 1
    /// Full-screen playback shows the whole picture, bars included.
    var detectsLetterbox = true
    private var letterboxTask: Task<Void, Never>?

    /// Identifies what was asked for, so a late result for an old title is dropped.
    private var requestID = UUID()
    private var hlsLoader: StageTrailerHLSLoader?
    private var statusObservation: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?
    private var loops = false

    /// Resolves the stream for a YouTube key and starts playing it.
    /// `autoplay`: the screen started it by itself (the Home stage, the Details hero),
    /// not the viewer.
    func play(youtubeKey: String, muted: Bool, loops: Bool = false, maxHeight: Int = 1080, autoplay: Bool = false) {
        stop()
        // Picture in Picture showing: trailers nobody asked for stay off (StagePlayerPiP.swift).
        guard StagePiPCoordinator.trailerMayPlay(autoplay: autoplay) else { return }
        let id = UUID()
        requestID = id
        self.loops = loops
        isMuted = muted
        phase = .loading
        Task { [weak self] in
            let stream = await YouTubeStreamExtractor.shared.stream(for: youtubeKey, maxHeight: maxHeight)
            guard let self, self.requestID == id else { return }
            guard let stream else {
                self.phase = .failed
                return
            }
            self.start(stream)
        }
    }

    /// Plays a direct HLS or MP4 address: Apple TV trailers from MyBluray.
    func play(url: URL, muted: Bool, loops: Bool = false, autoplay: Bool = false) {
        stop()
        // Picture in Picture showing: trailers nobody asked for stay off (StagePlayerPiP.swift).
        guard StagePiPCoordinator.trailerMayPlay(autoplay: autoplay) else { return }
        requestID = UUID()
        self.loops = loops
        isMuted = muted
        phase = .loading
        start(YouTubeTrailerStream(videoKey: url.absoluteString, source: .progressive(url: url, height: 1080), client: "direct"))
    }

    func stop() {
        requestID = UUID()
        statusObservation = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        if let timeObserver { player?.removeTimeObserver(timeObserver) }
        timeObserver = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        hlsLoader = nil
        letterboxTask?.cancel()
        letterboxTask = nil
        if letterboxZoom != 1 { letterboxZoom = 1 }
        isPaused = false
        currentTime = 0
        duration = 0
        if phase != .idle { phase = .idle }
    }

    func togglePause() {
        guard let player else { return }
        if isPaused { player.play() } else { player.pause() }
        isPaused.toggle()
    }

    func seek(by seconds: Double) {
        guard let player, duration > 0 else { return }
        let target = min(max(0, currentTime + seconds), max(0, duration - 1))
        currentTime = target
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    /// Called by the layer view when the first frame is ready.
    func markDisplaying() {
        if phase == .loading { phase = .playing }
    }

    private func start(_ stream: YouTubeTrailerStream) {
        let asset: AVURLAsset
        switch stream.source {
        case .hls(let master, _, _):
            let loader = StageTrailerHLSLoader(master: master)
            hlsLoader = loader
            asset = AVURLAsset(url: StageTrailerHLSLoader.masterURL(for: stream.videoKey))
            asset.resourceLoader.setDelegate(loader, queue: StageTrailerHLSLoader.queue)
        case .progressive(let url, _):
            asset = AVURLAsset(url: url)
        }

        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 4
        let player = AVPlayer(playerItem: item)
        player.isMuted = isMuted
        player.automaticallyWaitsToMinimizeStalling = true
        player.preventsDisplaySleepDuringVideoPlayback = false

        let id = requestID
        statusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            guard item.status == .failed else { return }
            Task { @MainActor [weak self] in
                guard let self, self.requestID == id else { return }
                AppLogger.shared.warn("[Trailer] playback failed", data: ["error": item.error?.localizedDescription ?? "unknown"])
                self.phase = .failed
            }
        }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.requestID == id else { return }
                if self.loops {
                    self.player?.seek(to: .zero)
                    self.player?.play()
                } else {
                    self.stop()
                }
            }
        }

        if tracksTime {
            timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { [weak self] time in
                Task { @MainActor [weak self] in
                    guard let self, self.requestID == id else { return }
                    self.currentTime = time.seconds.isFinite ? time.seconds : 0
                    let total = self.player?.currentItem?.duration.seconds ?? 0
                    if total.isFinite, total > 0 { self.duration = total }
                }
            }
        }

        if detectsLetterbox { startLetterboxDetection(item: item, id: id) }

        self.player = player
        player.play()
    }

    // MARK: Letterbox

    /// Samples frames while the first part of the trailer plays and, once the
    /// same bar size is seen several times in a row, publishes a zoom that
    /// crops it (the Mac's rule). Stops after that, or once the sampling window is over.
    private func startLetterboxDetection(item: AVPlayerItem, id: UUID) {
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        item.add(output)
        letterboxTask = Task { [weak self, weak item] in
            var tracker = LetterboxTracker()
            var samples = 0
            var missed = 0
            defer { item?.remove(output) }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: LetterboxDetector.sampleIntervalNanos)
                guard !Task.isCancelled, let self, let item, self.requestID == id else { return }
                guard self.phase == .playing, !self.isPaused else { continue }
                let position = item.currentTime().seconds
                let duration = item.duration.seconds
                if duration.isFinite, duration > 0, position >= duration * LetterboxDetector.sampleWindowFraction { return }

                let itemTime = output.itemTime(forHostTime: CACurrentMediaTime())
                samples += 1
                guard let buffer = output.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: nil) else {
                    missed += 1
                    if samples == 12 { print("[Trailer] letterbox: \(missed) of \(samples) samples had no frame") }
                    continue
                }
                let size = "\(CVPixelBufferGetWidth(buffer))x\(CVPixelBufferGetHeight(buffer))"
                guard let bar = LetterboxDetector.detectBar(in: buffer) else {
                    if samples == 12 { print("[Trailer] letterbox: no reading yet (\(size))") }
                    continue
                }
                if samples <= 12, samples % 4 == 0 { print("[Trailer] letterbox sample bar=\(String(format: "%.3f", bar)) frame=\(size)") }
                guard let zoom = tracker.onSample(bar) else { continue }
                print("[Trailer] letterbox zoom=\(String(format: "%.3f", zoom)) bar=\(String(format: "%.3f", bar)) frame=\(size)")
                self.letterboxZoom = zoom
                return
            }
        }
    }
}

// MARK: - HLS master loader

/// Serves the rewritten HLS master playlist to AVPlayer from a custom URL
/// scheme (same approach as `TrailerHLSLoader` in the Mac app). Only the master
/// goes through here; the variant playlists it lists are absolute https URLs.
final class StageTrailerHLSLoader: NSObject, AVAssetResourceLoaderDelegate {
    static let scheme = "flixor-trailer"
    static let queue = DispatchQueue(label: "flixor.trailer.hls-loader")

    private let master: Data

    init(master: String) {
        self.master = Data(master.utf8)
    }

    static func masterURL(for videoKey: String) -> URL {
        URL(string: "\(scheme)://youtube/\(videoKey)/master.m3u8")!
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest
    ) -> Bool {
        guard loadingRequest.request.url?.scheme == Self.scheme else { return false }
        if let info = loadingRequest.contentInformationRequest {
            info.contentType = "public.m3u-playlist"
            info.contentLength = Int64(master.count)
            info.isByteRangeAccessSupported = false
        }
        if let dataRequest = loadingRequest.dataRequest {
            let start = Int(dataRequest.requestedOffset)
            let length = dataRequest.requestsAllDataToEndOfResource
                ? master.count - start
                : min(dataRequest.requestedLength, master.count - start)
            if start >= 0, length > 0, start < master.count {
                dataRequest.respond(with: master.subdata(in: start..<(start + length)))
            }
        }
        loadingRequest.finishLoading()
        return true
    }
}

// MARK: - Video surface

/// The trailer picture with no controls. Reports when the first frame is ready
/// so the caller can fade it in over the artwork.
struct StageTrailerSurface: UIViewRepresentable {
    let player: AVPlayer?
    var gravity: AVLayerVideoGravity = .resizeAspectFill
    var onReady: () -> Void = {}

    func makeUIView(context: Context) -> PlayerLayerView {
        let view = PlayerLayerView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: PlayerLayerView, context: Context) {
        view.onReady = onReady
        view.playerLayer.videoGravity = gravity
        if view.playerLayer.player !== player {
            view.playerLayer.player = player
            view.observeReady()
        }
    }

    static func dismantleUIView(_ view: PlayerLayerView, coordinator: ()) {
        view.playerLayer.player = nil
    }

    final class PlayerLayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
        var onReady: () -> Void = {}
        private var observation: NSKeyValueObservation?

        func observeReady() {
            observation = playerLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] layer, _ in
                guard layer.isReadyForDisplay else { return }
                DispatchQueue.main.async { self?.onReady() }
            }
        }
    }
}

// MARK: - Finding a title's trailer

enum StageTrailerLookup {
    /// The best YouTube trailer key for a title, through the Home view model's
    /// TMDB lookup (trailers first, official first) and its cache.
    /// MyBluray's Apple TV trailer for a title, the first choice wherever a
    /// trailer plays behind a title (Settings > MyBluray: Apple TV trailers and
    /// High-Quality Trailers). Nil when those are off or the title has none.
    /// Trailer before teaser, as on Details.
    @MainActor
    static func appleTrailerURL(for item: MediaItem) async -> URL? {
        let defaults = UserDefaults.standard
        guard defaults.myblurayOptionActive(.appleTrailers), defaults.myblurayOptionActive(.highQualityTrailers) else { return nil }
        guard let identity = await MediaIdentityResolver.shared.tmdbIdentity(for: item),
              let imdb = await MediaIdentityResolver.shared.imdbId(tmdbId: identity.id, isShow: identity.mediaType != .movie),
              let title = try? await MyBlurayService.shared.title(imdbId: imdb) else { return nil }
        func rank(_ video: MBVideo) -> Int {
            let label = (video.title ?? "").trimmingCharacters(in: .whitespaces).lowercased()
            let kind = (video.kind ?? "trailer").lowercased()
            return label == "teaser" ? 1 : (kind == "trailer" ? 0 : 2)
        }
        let videos = title.directAppleVideos.enumerated()
            .filter { rank($0.element) <= 1 }
            .sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }
        return videos.first.flatMap { $0.element.playbackUrl }.flatMap(URL.init(string:))
    }

    @MainActor
    static func youtubeKey(for item: MediaItem, using viewModel: TVHomeViewModel) async -> String? {
        guard let trailer = await viewModel.focusedPreviewTrailer(for: item),
              trailer.site.lowercased() == "youtube", !trailer.key.isEmpty else { return nil }
        return trailer.key
    }
}
