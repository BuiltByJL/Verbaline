import Foundation

/// Records what the Mac itself is playing (the song, clean, before it reaches the speakers) while you dictate with
/// music on the MacBook speakers. LiteEcho then compares the two and drops the lyrics the mic picked up.
/// Lite's own sounds are left out (SystemAudioTap with no process list = everything except this app).
/// Drained to 16 kHz once a second so a 10-minute talk stays about 38 MB, not 115 MB at the tap's own rate.
final class LiteSongTap {
    private let tap = SystemAudioTap()
    private var timer: DispatchSourceTimer?
    private let queue = DispatchQueue(label: "Verbaline.lite.songTap", qos: .utility)   // drain and stop take turns here
    private var song: [Float] = []   // 16 kHz mono, only touched on `queue`
    private(set) var failed: String?

    /// Starts recording the Mac's sound. Never throws: on failure (permission off, no output device) `failed` says why
    /// and stop() returns nothing, so Lite falls back to the old music filter.
    func start() {
        do { try tap.start() } catch { failed = error.localizedDescription; return }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 1, repeating: 1)
        t.setEventHandler { [weak self] in self?.drain() }
        t.resume()
        timer = t
    }

    private func drain() {
        let rate = tap.sampleRate
        let chunk = SystemAudioTap.resample(tap.takeNew(), from: rate, to: 16_000)
        guard !chunk.isEmpty else { return }
        song.append(contentsOf: chunk)
    }

    /// The song as 16 kHz mono, and when its first sample was captured (system uptime), or nil if nothing was recorded.
    func stop() -> (samples: [Float], startedAt: TimeInterval)? {
        guard failed == nil else { return nil }
        let all: [Float] = queue.sync {   // waits for a drain in progress, so no piece is lost
            timer?.cancel(); timer = nil
            song.append(contentsOf: tap.stop())   // stops the tap; returns what wasn't drained yet, at 16 kHz
            let out = song; song = []; return out
        }
        let startedAt = tap.startedAt
        guard let startedAt, !all.isEmpty else { return nil }
        return (all, startedAt)
    }

    /// True when the recorded song is basically silent: the tap gave zeros (macOS does this when the
    /// System Audio Recording permission is off) or nothing was actually playing.
    static func isSilent(_ x: [Float]) -> Bool {
        var peak: Float = 0
        for v in x where abs(v) > peak { peak = abs(v) }
        return peak < 0.003   // about -50 dB
    }
}
