import Foundation

/// Removes song lyrics that leaked from the MacBook speakers into the mic.
/// Lite records what the Mac is playing (the song, clean) next to the mic. Both are turned into timed words;
/// mic words the song sang at the same moment (within `window` seconds) are the leak.
/// Apple's engine hears the mic copy of a song differently from the clean copy ("there's more sunlight" vs
/// "feels more like home"), so a leaked phrase is recognized by timing plus a few matching words:
///  - A phrase (words without a pause over 0.5 s) is dropped whole when at least 1 in 4 of its words match the song
///    (one of them not a common word) and 60% of its words line up in time with sung words: the leak while you're quiet.
///  - Inside your own phrases, only runs of 2+ song words in a row are dropped: a lyric fragment under your voice.
///    Inside such a phrase, 6+ words in a row that don't match the song (common words aside) are yours and stay.
///  - A long sentence of yours that shares one word with the song is kept, and so is a run of only common words.
/// Tuned on 51 test mixes (2026-11-23): song alone typed nothing; your words lost about the same as with no filter.
/// Tested in tests/lite_echo_test.swift.
enum LiteEcho {
    struct TimedWord: Equatable {
        let text: String       // as transcribed, with its punctuation ("table,")
        let start: Double      // seconds from the start of the recording
        let end: Double
    }

    static let window = 1.0          // a matching word counts if the song sang it within this many seconds
    static let alignWindow = 0.5     // a mic word "lines up" with the song if a sung word starts this close to it
    static let phraseGap = 0.5       // a pause longer than this starts a new phrase
    static let matchShare = 0.25     // at least this share of a phrase's words match the song (and at least 1)...
    static let alignShare = 0.6      // ...and this share line up in time with sung words: the phrase is song
    static let ownRun = 6            // inside a song phrase, this many non-matching words in a row are yours

    static func removeSong(mic: [TimedWord], song: [TimedWord]) -> String {
        guard !mic.isEmpty else { return "" }
        guard !song.isEmpty else { return join(mic) }
        let songNorm = song.map { (w: norm($0.text), start: $0.start) }
        let isSong = mic.map { m -> Bool in
            let n = norm(m.text)
            guard !n.isEmpty else { return false }
            return songNorm.contains { abs($0.start - m.start) <= window && same(n, $0.w) }
        }
        let lined = mic.map { m in song.contains { abs($0.start - m.start) <= alignWindow } }

        var keep = Array(repeating: true, count: mic.count)
        // Phrases
        var start = 0
        for i in 1...mic.count {
            let endOfPhrase = i == mic.count || mic[i].start - mic[i - 1].end > phraseGap
            guard endOfPhrase else { continue }
            let range = start..<i
            let songCount = range.filter { isSong[$0] }.count
            let realSong = range.contains { isSong[$0] && !common.contains(norm(mic[$0].text)) }
            let linedShare = Double(range.filter { lined[$0] }.count) / Double(range.count)
            if realSong && Double(songCount) >= max(1, matchShare * Double(range.count)) && linedShare >= alignShare {
                for k in range { keep[k] = false }
                // ...except a stretch of `ownRun`+ words in a row that don't match the song: that's you, talking
                // straight into the leak without a pause.
                // A common word ("you") matching the song by chance doesn't break the stretch.
                let breaks = { (x: Int) in isSong[x] && !common.contains(norm(mic[x].text)) }
                var k = range.lowerBound
                while k < range.upperBound {
                    guard !breaks(k) else { k += 1; continue }
                    var e = k
                    while e + 1 < range.upperBound && !breaks(e + 1) { e += 1 }
                    if e - k + 1 >= ownRun { for x in k...e { keep[x] = true } }
                    k = e + 1
                }
            } else {
                // runs of 2+ song words inside your own phrase
                var k = range.lowerBound
                while k < range.upperBound {
                    guard isSong[k] else { k += 1; continue }
                    var e = k
                    while e + 1 < range.upperBound && isSong[e + 1] { e += 1 }
                    if e > k, (k...e).contains(where: { !common.contains(norm(mic[$0].text)) }) { for x in k...e { keep[x] = false } }
                    k = e + 1
                }
            }
            start = i
        }
        return join(zip(mic, keep).filter { $0.1 }.map { $0.0 })
    }

    /// Words too common to prove anything on their own ("on the" matching the song is a coincidence).
    static let common: Set<String> = ["a", "an", "the", "i", "you", "he", "she", "it", "we", "they", "me", "my", "your",
        "is", "are", "was", "were", "be", "am", "do", "to", "of", "in", "on", "at", "for", "with", "and", "or", "but",
        "so", "that", "this", "it's", "i'm", "just", "if", "not", "no", "yeah", "oh", "up", "out", "all", "get", "got"]

    private static func join(_ words: [TimedWord]) -> String {
        words.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    static func norm(_ s: String) -> String {
        String(s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == "'" })
    }

    /// Same word, or a near-spelling from the speaker-to-mic copy ("tables"/"table", "checks"/"check").
    static func same(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        guard a.count >= 4, b.count >= 4, abs(a.count - b.count) <= 1 else { return false }
        return distance(Array(a), Array(b)) <= 1
    }

    private static func distance(_ a: [Character], _ b: [Character]) -> Int {
        var prev = Array(0...b.count)
        for i in 1...a.count {
            var cur = [i] + Array(repeating: 0, count: b.count)
            for j in 1...b.count {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            prev = cur
        }
        return prev[b.count]
    }
}
