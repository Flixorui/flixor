//
//  StageFeedback.swift
//  FlixorTV
//
//  What the system focus engine would have given for free: a quiet tick when
//  focus moves and a VoiceOver announcement of what now has focus. The new UI
//  keeps focus itself (see StageRemote.swift), so the shell asks for both.
//
//  Sounds are short generated tones played as system sounds, so they never
//  touch the app's audio session (a trailer or background music keeps playing).
//

import AudioToolbox
import UIKit

/// A screen that can say, in words, what has focus (for VoiceOver).
@MainActor
protocol StageSpeaking {
    /// "Dune, movie, 2 of 12" rather than the test place "home.row.0.1".
    var spokenFocus: String? { get }
}

@MainActor
final class StageFeedback {
    static let shared = StageFeedback()

    enum Sound: CaseIterable {
        case move, select, back

        /// Frequency sweep, length and loudness of the tone.
        fileprivate var shape: (from: Double, to: Double, seconds: Double, gain: Double) {
            switch self {
            case .move: return (1250, 1050, 0.022, 0.16)
            case .select: return (880, 1320, 0.05, 0.2)
            case .back: return (760, 520, 0.045, 0.16)
            }
        }
    }

    private static let soundsKey = "stage.navigationSounds"

    /// Appearance > Sound. On unless turned off.
    var soundsEnabled: Bool {
        get { UserDefaults.standard.object(forKey: Self.soundsKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Self.soundsKey) }
    }

    private var soundIDs: [Sound: SystemSoundID] = [:]
    private var lastAnnouncement: String?

    private init() {}

    func play(_ sound: Sound) {
        guard soundsEnabled else { return }
        if soundIDs.isEmpty { prepare() }
        if let id = soundIDs[sound] { AudioServicesPlaySystemSound(id) }
    }

    /// Speaks what has focus when VoiceOver is on. The same text twice in a
    /// row is spoken once (a press that did not move focus).
    func announce(_ text: String?) {
        guard UIAccessibility.isVoiceOverRunning, let text, !text.isEmpty, text != lastAnnouncement else { return }
        lastAnnouncement = text
        UIAccessibility.post(notification: .announcement, argument: text)
    }

    /// The next announcement is spoken even if it repeats the last one (a new screen opened).
    func forgetLastAnnouncement() { lastAnnouncement = nil }

    // MARK: Tones

    private func prepare() {
        let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("StageSounds", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for sound in Sound.allCases {
            let url = folder.appendingPathComponent("\(sound).wav")
            guard (try? Self.wave(for: sound).write(to: url, options: .atomic)) != nil else { continue }
            var id: SystemSoundID = 0
            if AudioServicesCreateSystemSoundID(url as CFURL, &id) == kAudioServicesNoError { soundIDs[sound] = id }
        }
    }

    /// A mono 16-bit WAV: a sine sweep with a fast attack and an exponential tail.
    private static func wave(for sound: Sound) -> Data {
        let rate = 44_100.0
        let shape = sound.shape
        let count = Int(rate * shape.seconds)
        var samples = Data(capacity: count * 2)
        var phase = 0.0
        for index in 0..<count {
            let progress = Double(index) / Double(count)
            let frequency = shape.from + (shape.to - shape.from) * progress
            phase += 2 * .pi * frequency / rate
            let attack = min(1, Double(index) / (rate * 0.002))
            let envelope = attack * exp(-5 * progress)
            let value = Int16(max(-1, min(1, sin(phase) * envelope * shape.gain)) * Double(Int16.max))
            withUnsafeBytes(of: value.littleEndian) { samples.append(contentsOf: $0) }
        }

        func bytes<T: FixedWidthInteger>(_ value: T) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        var data = Data()
        data.append(contentsOf: Array("RIFF".utf8)); data.append(bytes(UInt32(36 + samples.count)))
        data.append(contentsOf: Array("WAVEfmt ".utf8)); data.append(bytes(UInt32(16)))
        data.append(bytes(UInt16(1))); data.append(bytes(UInt16(1)))
        data.append(bytes(UInt32(rate))); data.append(bytes(UInt32(rate * 2)))
        data.append(bytes(UInt16(2))); data.append(bytes(UInt16(16)))
        data.append(contentsOf: Array("data".utf8)); data.append(bytes(UInt32(samples.count)))
        data.append(samples)
        return data
    }
}
