import Foundation
import AVFoundation

// music_quiet_voice_test: with music playing, a quiet voice (around -50 dB, as measured in real dictations) must
// not be thrown away by the stricter music gate. Before 2026-11-23 its -46 dB floor cut most of such a voice:
// on real human clips at that level Whisper got 38-44% of words wrong and lost the ends of sentences.
//   music_quiet_voice_test <speech.wav>     (16 kHz mono, normal speaking level)
// Exit code: 0 = all PASS.

@main struct MusicQuietVoiceTest {
    static var failed = 0
    static func check(_ ok: Bool, _ name: String) { print("\(ok ? "PASS" : "FAIL")  \(name)"); if !ok { failed += 1 } }

    static func main() {
        let f = try! AVAudioFile(forReading: URL(fileURLWithPath: CommandLine.arguments[1]))
        let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length))!
        try! f.read(into: b)
        let speech = Array(UnsafeBufferPointer(start: b.floatChannelData![0], count: Int(b.frameLength)))

        // Level of the loud parts: the 90th-percentile 20 ms frame (the clip's pauses don't count).
        func loudDB(_ x: [Float]) -> Double {
            let fr = stride(from: 0, to: x.count - 320, by: 320).map { i -> Double in
                var ms: Float = 0; for j in i..<i + 320 { ms += x[j] * x[j] }; return 10 * log10(Double(max(ms / 320, 1e-12)))
            }.sorted()
            return fr[Int(Double(fr.count - 1) * 0.9)]
        }
        for target in [-40.0, -46.0, -50.0] {
            let gain = Float(pow(10, (target - loudDB(speech)) / 20))
            let x = speech.map { $0 * gain }
            let plain = SpeechGate.process(x, sampleRate: 16000)
            let music = SpeechGate.process(x, sampleRate: 16000, params: SpeechGate.musicParams)
            let kept = plain.outputSeconds > 0 ? music.outputSeconds / plain.outputSeconds : 0
            check(music.hasSpeech && kept >= 0.9,
                  String(format: "voice at %.0f dB with music on: keeps %.0f%% of what the normal gate keeps", target, kept * 100))
        }
        print(failed == 0 ? "ALL PASS" : "\(failed) FAILED")
        exit(failed == 0 ? 0 : 1)
    }
}
