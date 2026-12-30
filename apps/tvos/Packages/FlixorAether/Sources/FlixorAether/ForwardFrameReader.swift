#if os(macOS)
// Reads a film forwards and hands over small pictures of it, for X-Ray. The engine's own
// FrameExtractor decodes in software on two threads, which is hardly faster than a 4K film plays;
// this one uses the Mac's video decoder. FFmpeg here has no networking, hence WebFileSource.

import AetherLibavcodec
import AetherLibavformat
import AetherLibavutil
import AetherLibswscale
import CoreImage
import CoreVideo
import Foundation

/// Used from one thread, except `cancel()`.
public final class ForwardFrameReader: @unchecked Sendable {
    public struct Picture: Sendable {
        /// Seconds from the start of the film.
        public let time: Double
        /// RGBA, top row first, no padding between rows.
        public let pixels: [UInt8]
        public let width: Int
        public let height: Int
    }

    public enum Step: Sendable {
        case picture(Picture)
        case ended
        case failed
    }

    private static let endOfFile: Int32 = -541_478_725 // AVERROR_EOF
    private static let tryAgain: Int32 = -EAGAIN
    private static let ioError: Int32 = -EIO
    private static let noTimestamp = Int64.min
    private static let ioBufferSize: Int32 = 256 << 10

    private let source: WebFileSource?
    private let fileURL: URL?
    private let width: Int
    private let lock = NSLock()
    private var isCancelled = false

    private var format: UnsafeMutablePointer<AVFormatContext>?
    private var io: UnsafeMutablePointer<AVIOContext>?
    private var decoder: UnsafeMutablePointer<AVCodecContext>?
    private var hardware: UnsafeMutablePointer<AVBufferRef>?
    private var scaler: UnsafeMutablePointer<SwsContext>?
    private var frame = av_frame_alloc()
    private var packet = av_packet_alloc()
    private var streamIndex: Int32 = -1
    private var secondsPerTick = 0.0
    private var startTime = 0.0
    private var isDraining = false
    private let images = CIContext(options: [.cacheIntermediates: false, .workingFormat: CIFormat.RGBAh])
    private let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

    /// `width`: of the pictures, at most.
    public init(url: URL, headers: [String: String], trustsAnyCertificate: Bool, width: Int) {
        let isWeb = ["http", "https"].contains(url.scheme?.lowercased() ?? "")
        source = isWeb ? WebFileSource(url: url, headers: headers, trustsAnyCertificate: trustsAnyCertificate) : nil
        fileURL = isWeb ? nil : url
        self.width = width
    }

    deinit { close() }

    /// Blocking. False when the file can't be read, or its colours need the engine
    /// (Dolby Vision profile 5).
    public func open() -> Bool {
        guard format == nil, var context = avformat_alloc_context() else { return false }
        if let source {
            let buffer = av_malloc(Int(Self.ioBufferSize))?.assumingMemoryBound(to: UInt8.self)
            io = avio_alloc_context(buffer, Self.ioBufferSize, 0, Unmanaged.passUnretained(source).toOpaque(), { opaque, buffer, count in
                guard let opaque, let buffer else { return ForwardFrameReader.ioError }
                let read = Unmanaged<WebFileSource>.fromOpaque(opaque).takeUnretainedValue().read(into: buffer, count: Int(count))
                return read > 0 ? Int32(read) : (read == 0 ? ForwardFrameReader.endOfFile : ForwardFrameReader.ioError)
            }, nil, { opaque, offset, whence in
                guard let opaque else { return -1 }
                let source = Unmanaged<WebFileSource>.fromOpaque(opaque).takeUnretainedValue()
                if whence & 0x10000 != 0 { return source.fetchSize() } // AVSEEK_SIZE
                guard whence & 0xFFFF == SEEK_SET else { return -1 }
                return source.seek(to: offset) ? offset : -1
            })
            guard io != nil else { avformat_free_context(context); return false }
            context.pointee.pb = io
        }
        var opened: UnsafeMutablePointer<AVFormatContext>? = context
        // On failure this frees the context (not `io`).
        guard avformat_open_input(&opened, fileURL?.path ?? "", nil, nil) >= 0, let ready = opened else { return false }
        context = ready
        format = ready
        guard avformat_find_stream_info(context, nil) >= 0 else { return false }

        var codec: UnsafePointer<AVCodec>?
        streamIndex = av_find_best_stream(context, AVMEDIA_TYPE_VIDEO, -1, -1, &codec, 0)
        guard streamIndex >= 0, let codec, let stream = context.pointee.streams[Int(streamIndex)],
              let parameters = stream.pointee.codecpar, !Self.isProfile5(parameters) else { return false }
        for index in 0..<Int(context.pointee.nb_streams) where index != Int(streamIndex) {
            context.pointee.streams[index]?.pointee.discard = AVDISCARD_ALL
        }
        secondsPerTick = Double(stream.pointee.time_base.num) / Double(max(1, stream.pointee.time_base.den))
        if context.pointee.start_time != Self.noTimestamp { startTime = Double(context.pointee.start_time) / 1_000_000 }

        guard let decoder = avcodec_alloc_context3(codec) else { return false }
        self.decoder = decoder
        guard avcodec_parameters_to_context(decoder, parameters) >= 0 else { return false }
        if av_hwdevice_ctx_create(&hardware, AV_HWDEVICE_TYPE_VIDEOTOOLBOX, nil, nil, 0) >= 0 {
            decoder.pointee.hw_device_ctx = av_buffer_ref(hardware)
        }
        decoder.pointee.thread_count = 4
        // Pictures no other picture needs are left out: a sample may come a few frames late.
        decoder.pointee.skip_frame = AVDISCARD_NONREF
        decoder.pointee.skip_loop_filter = AVDISCARD_ALL
        return avcodec_open2(decoder, codec, nil) >= 0
    }

    /// Goes on from the keyframe before `time`.
    public func seek(to time: Double) {
        guard let format, let decoder else { return }
        let target = Int64((max(0, time) + startTime) * 1_000_000)
        if avformat_seek_file(format, -1, Int64.min, target, target, 0) < 0 {
            av_seek_frame(format, -1, target, 1) // AVSEEK_FLAG_BACKWARD
        }
        avcodec_flush_buffers(decoder)
        isDraining = false
    }

    /// The next picture at or after `time`. Blocking.
    public func next(from time: Double) -> Step {
        guard let format, let decoder, let frame, let packet else { return .failed }
        while true {
            lock.lock()
            let isCancelled = isCancelled
            lock.unlock()
            if isCancelled { return .failed }

            let received = avcodec_receive_frame(decoder, frame)
            if received >= 0 {
                defer { av_frame_unref(frame) }
                let stamp = frame.pointee.best_effort_timestamp
                guard stamp != Self.noTimestamp else { continue }
                let seconds = Double(stamp) * secondsPerTick - startTime
                guard seconds >= time - 0.001 else { continue }
                guard let picture = autoreleasepool(invoking: { picture(of: frame, at: seconds) }) else { return .failed }
                return .picture(picture)
            }
            if received == Self.endOfFile { return .ended }
            guard received == Self.tryAgain, !isDraining else { return .failed }

            let read = av_read_frame(format, packet)
            if read < 0 {
                // The end, or the connection is gone for good.
                guard read == Self.endOfFile else { return .failed }
                isDraining = true
                avcodec_send_packet(decoder, nil)
                continue
            }
            // A damaged packet only costs its own pictures.
            if packet.pointee.stream_index == streamIndex { avcodec_send_packet(decoder, packet) }
            av_packet_unref(packet)
        }
    }

    /// Any thread: a blocked call gives up.
    public func cancel() {
        lock.lock()
        isCancelled = true
        lock.unlock()
        source?.cancel()
    }

    public func close() {
        source?.close()
        if decoder != nil { avcodec_free_context(&decoder) }
        if hardware != nil { av_buffer_unref(&hardware) }
        if format != nil { avformat_close_input(&format) }
        if let io {
            av_free(io.pointee.buffer)
            avio_context_free(&self.io)
        }
        if let scaler { sws_freeContext(scaler); self.scaler = nil }
        if frame != nil { av_frame_free(&frame) }
        if packet != nil { av_packet_free(&packet) }
    }

    // MARK: Pictures

    private static func isProfile5(_ parameters: UnsafeMutablePointer<AVCodecParameters>) -> Bool {
        guard let entry = av_packet_side_data_get(parameters.pointee.coded_side_data, parameters.pointee.nb_coded_side_data, AV_PKT_DATA_DOVI_CONF),
              let data = entry.pointee.data, entry.pointee.size >= 8 else { return false }
        // AVDOVIDecoderConfigurationRecord: versions, profile, level, three flags, base layer kind (0 = none SDR/HDR10 shows).
        return data[7] == 0
    }

    private func picture(of frame: UnsafeMutablePointer<AVFrame>, at time: Double) -> Picture? {
        let buffer: CVPixelBuffer
        if frame.pointee.format == AV_PIX_FMT_VIDEOTOOLBOX.rawValue {
            guard let data = frame.pointee.data.3 else { return nil }
            buffer = Unmanaged<CVPixelBuffer>.fromOpaque(data).takeUnretainedValue()
        } else {
            guard let scaled = scaled(frame) else { return nil }
            buffer = scaled
        }
        Self.setColours(of: buffer, from: frame)

        let crop = CVImageBufferGetCleanRect(buffer)
        var image = CIImage(cvPixelBuffer: buffer, options: [.toneMapHDRtoSDR: true])
        let aspect = frame.pointee.sample_aspect_ratio
        let stretch = aspect.num > 0 && aspect.den > 0 ? Double(aspect.num) / Double(aspect.den) : 1
        let shown = Double(frame.pointee.width) * stretch
        guard shown > 0, frame.pointee.height > 0, crop.width > 0, crop.height > 0 else { return nil }
        let outWidth = min(width, Int(shown.rounded()))
        let outHeight = max(1, Int((Double(outWidth) * Double(frame.pointee.height) / shown).rounded()))
        image = image.transformed(by: CGAffineTransform(scaleX: Double(outWidth) / image.extent.width, y: Double(outHeight) / image.extent.height),
                                  highQualityDownsample: true)
        var pixels = [UInt8](repeating: 0, count: outWidth * outHeight * 4)
        pixels.withUnsafeMutableBytes {
            images.render(image, toBitmap: $0.baseAddress!, rowBytes: outWidth * 4,
                          bounds: CGRect(x: 0, y: 0, width: outWidth, height: outHeight), format: .RGBA8, colorSpace: sRGB)
        }
        return Picture(time: time, pixels: pixels, width: outWidth, height: outHeight)
    }

    /// A software-decoded frame, smaller, as a pixel buffer Core Image takes.
    private func scaled(_ frame: UnsafeMutablePointer<AVFrame>) -> CVPixelBuffer? {
        let source = frame.pointee
        let outWidth = min(width, Int(source.width)) & ~1
        let outHeight = Int((Double(outWidth) * Double(source.height) / Double(max(1, source.width))).rounded()) & ~1
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, outWidth, outHeight, kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &made)
        guard let buffer = made else { return nil }
        scaler = sws_getCachedContext(scaler, source.width, source.height, AVPixelFormat(source.format),
                                      Int32(outWidth), Int32(outHeight), AV_PIX_FMT_P010LE, 1 << 1, nil, nil, nil) // SWS_BILINEAR
        guard let scaler else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        var planes: [UnsafeMutablePointer<UInt8>?] = (0..<2).map { CVPixelBufferGetBaseAddressOfPlane(buffer, $0)?.assumingMemoryBound(to: UInt8.self) } + [nil, nil]
        let strides: [Int32] = (0..<2).map { Int32(CVPixelBufferGetBytesPerRowOfPlane(buffer, $0)) } + [0, 0]
        let input: [UnsafePointer<UInt8>?] = [source.data.0, source.data.1, source.data.2, source.data.3].map { $0.map { UnsafePointer($0) } }
        let inputStrides = [source.linesize.0, source.linesize.1, source.linesize.2, source.linesize.3]
        let rows = planes.withUnsafeMutableBufferPointer { sws_scale(scaler, input, inputStrides, 0, source.height, $0.baseAddress, strides) }
        return rows > 0 ? buffer : nil
    }

    /// The film's colour description, with the usual one where the file has none.
    private static func setColours(of buffer: CVPixelBuffer, from frame: UnsafeMutablePointer<AVFrame>) {
        let isSmall = frame.pointee.height < 720
        let matrix: CFString = switch frame.pointee.colorspace {
        case AVCOL_SPC_BT2020_NCL, AVCOL_SPC_BT2020_CL: kCVImageBufferYCbCrMatrix_ITU_R_2020
        case AVCOL_SPC_SMPTE170M, AVCOL_SPC_BT470BG: kCVImageBufferYCbCrMatrix_ITU_R_601_4
        case AVCOL_SPC_BT709: kCVImageBufferYCbCrMatrix_ITU_R_709_2
        default: isSmall ? kCVImageBufferYCbCrMatrix_ITU_R_601_4 : kCVImageBufferYCbCrMatrix_ITU_R_709_2
        }
        let primaries: CFString = switch frame.pointee.color_primaries {
        case AVCOL_PRI_BT2020: kCVImageBufferColorPrimaries_ITU_R_2020
        case AVCOL_PRI_SMPTE432: kCVImageBufferColorPrimaries_P3_D65
        default: kCVImageBufferColorPrimaries_ITU_R_709_2
        }
        let transfer: CFString = switch frame.pointee.color_trc {
        case AVCOL_TRC_SMPTE2084: kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ
        case AVCOL_TRC_ARIB_STD_B67: kCVImageBufferTransferFunction_ITU_R_2100_HLG
        default: kCVImageBufferTransferFunction_ITU_R_709_2
        }
        CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, matrix, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, primaries, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, transfer, .shouldPropagate)
    }
}
#endif
