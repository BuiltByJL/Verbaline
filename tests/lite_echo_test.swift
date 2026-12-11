import Foundation

// lite_echo_test: with music on the MacBook speakers, the mic also hears the song, and its lyrics get typed
// (2026-11-23, music at 70% on the MacBook speakers: a line of the song was typed while nobody was talking).
// The "song" words below are made up; they keep the shape of the real test (word timing, shared and near-spelled words).
// Lite also records what the Mac is playing and drops mic words that the song sang at the same moment.
// Exit code: 0 = all PASS.

@main struct LiteEchoTest {
    static var failed = 0
    static func check(_ ok: Bool, _ name: String) { print("\(ok ? "PASS" : "FAIL")  \(name)"); if !ok { failed += 1 } }

    /// Words spaced 0.3 s apart starting at `at`.
    static func words(_ text: String, at: Double, step: Double = 0.3) -> [LiteEcho.TimedWord] {
        text.split(separator: " ").enumerated().map { i, w in
            LiteEcho.TimedWord(text: String(w), start: at + Double(i) * step, end: at + Double(i) * step + 0.25)
        }
    }

    static func main() {
        let song = words("Now running to get warm blankets on the table tonight sing more but at last", at: 1.0)

        // 1. You say nothing; the mic hears the song (a little garbled, a little late).
        let leak = words("Now running to get warm blankets in the tables tonight sing more", at: 1.15)
        check(LiteEcho.removeSong(mic: leak, song: song) == "", "song alone is dropped completely")

        // 2. You talk, then the song leaks in during a pause, then you talk again.
        let mine1 = words("Okay so this is me talking.", at: 0.0)
        let leak2 = words("running to get warm blankets", at: 1.35)
        let mine2 = words("Send the report to Sarah tomorrow.", at: 4.0)
        let mixed = LiteEcho.removeSong(mic: mine1 + leak2 + mine2, song: song)
        check(mixed == "Okay so this is me talking. Send the report to Sarah tomorrow.",
              "your words stay, the leaked lyrics go (got \"\(mixed)\")")

        // 3. You happen to say a common word the song also sings at that moment.
        let common = words("I put it on the shelf", at: 2.9)
        check(LiteEcho.removeSong(mic: common, song: song) == "I put it on the shelf",
              "a single shared word (\"on\", \"the\") doesn't delete your sentence")

        // 4. The same lyric words, but long before / after the song sang them, are yours.
        let later = words("running to get warm blankets", at: 30)
        check(LiteEcho.removeSong(mic: later, song: song) == "running to get warm blankets",
              "the same words at a different time are kept")

        // 5. No song recorded (no permission, headphones): text unchanged.
        let plain = words("Nothing to remove here at all.", at: 0)
        check(LiteEcho.removeSong(mic: plain, song: []) == "Nothing to remove here at all.", "no song: unchanged")

        // 6. Empty mic.
        check(LiteEcho.removeSong(mic: [], song: song) == "", "nothing said: empty")

        // 7. The mic copy is heard differently from the clean song; only "more" matches, but every word lines up.
        let garbled = words("Wait, there's more sunlight?", at: 1.0, step: 0.4)
        let sung = words("feels more like home", at: 1.05, step: 0.4)
        check(LiteEcho.removeSong(mic: garbled, song: sung) == "", "a garbled lyric phrase that lines up with the song is dropped")

        // 8. A long sentence of yours over a busy song, sharing one word ("table") at that moment: kept whole.
        let mine = words("Can you move the meeting to Thursday and put the notes on my table before lunch please", at: 1.0)
        let busy = words("Now running to get warm blankets on the old table tonight sing more but at last we try", at: 1.05)
        let out = LiteEcho.removeSong(mic: mine, song: busy)
        check(out == "Can you move the meeting to Thursday and put the notes on my table before lunch please",
              "one shared word doesn't delete a long sentence of yours (got \"\(out)\")")

        // 9. Talking straight into a leak with no pause; "you" matches the song by chance (test mix, 2026-11-23).
        let q = words("Are you celebrating your first born? Paint every window?", at: 1.2)
        let s9 = words("of what we found you paint every window.", at: 1.0)
        let got9 = LiteEcho.removeSong(mic: q, song: s9)
        check(got9 == "Are you celebrating your first born?", "your sentence survives a leak right after it (got \"\(got9)\")")

        print(failed == 0 ? "ALL PASS" : "\(failed) FAILED")
        exit(failed == 0 ? 0 : 1)
    }
}
