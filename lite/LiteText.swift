import Foundation

/// Verbaline Lite's text step: raw words from Apple's engine → the text that gets pasted.
/// Kept apart from the app so it can be tested on its own (tests/lite_text_test.swift).
enum LiteText {
    /// Sounds Apple's engine sometimes "hears" in near-silence. Only a dictation made of nothing else is dropped.
    static let fillers: Set<String> = ["uh", "um", "mhm", "mm", "hmm", "hm", "ah", "er", "uhm", "mmhmm", "uhhuh"]

    /// "" when the text is only fillers and punctuation (or empty); otherwise the text unchanged.
    static func dropFillerOnly(_ text: String) -> String {
        let words = text.lowercased()
            .components(separatedBy: CharacterSet.letters.inverted)
            .filter { !$0.isEmpty }
        return words.allSatisfy { fillers.contains($0) } ? "" : text
    }

    /// Apple's engine writes small ordinals as digits ("a 2nd", "the 1st place"). In dictated prose 1st-9th read
    /// better spelled out, so they become words, except in dates ("May 2nd", "the 2nd of June"). 10th and up stay.
    static func spellOrdinals(_ text: String) -> String {
        let words = ["1st": "first", "2nd": "second", "3rd": "third", "4th": "fourth", "5th": "fifth",
                     "6th": "sixth", "7th": "seventh", "8th": "eighth", "9th": "ninth"]
        let months = Set(["january", "february", "march", "april", "may", "june", "july", "august", "september",
                          "october", "november", "december", "jan", "feb", "mar", "apr", "jun", "jul", "aug",
                          "sep", "sept", "oct", "nov", "dec"])
        guard let re = try? NSRegularExpression(pattern: "(?<![\\w.])([1-9])(st|nd|rd|th)(?!\\w)", options: .caseInsensitive)
        else { return text }
        let ns = text as NSString
        var out = text
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)).reversed() {
            let token = ns.substring(with: m.range).lowercased()
            guard var word = words[token] else { continue }
            let before = ns.substring(to: m.range.location)
            let after = ns.substring(from: m.range.location + m.range.length)
            let prevWord = before.split(whereSeparator: { !$0.isLetter }).last.map { $0.lowercased() } ?? ""
            let nextWords = after.split(whereSeparator: { !$0.isLetter }).prefix(2).map { $0.lowercased() }
            if months.contains(prevWord) { continue }
            if nextWords.count == 2, nextWords[0] == "of", months.contains(nextWords[1]) { continue }
            let trimmed = before.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || ".!?".contains(trimmed.last!) { word = word.prefix(1).uppercased() + word.dropFirst() }
            out = (out as NSString).replacingCharacters(in: m.range, with: word)
        }
        return out
    }

    /// Filler check, then cleanup (AI when `useAI`, rules otherwise), then the word list's replacement lines.
    static func finish(raw: String, cleaner: TextCleaner, dictionary: PersonalDictionary, useAI: Bool) async -> String {
        let said = dropFillerOnly(raw.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !said.isEmpty else { return "" }
        let cleaned = await cleaner.clean(said, useLLM: useAI)
        return dictionary.apply(to: spellOrdinals(cleaned)).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
