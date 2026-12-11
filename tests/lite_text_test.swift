import Foundation

// lite_text_test: Verbaline Lite's text step. Apple's engine sometimes "hears" a lone filler ("uh", "Mhm.") in
// near-silence (2 of 18 silent clips on 2026-11-23); those are dropped. Real words stay, and the word list's
// "heard -> written" lines still fix the text.
// Exit code: 0 = all PASS.

@main struct LiteTextTest {
    static var failed = 0
    static func check(_ ok: Bool, _ name: String) { print("\(ok ? "PASS" : "FAIL")  \(name)"); if !ok { failed += 1 } }

    static func main() async {
        let drop = LiteText.dropFillerOnly
        check(drop("uh") == "", "a lone \"uh\" is dropped")
        check(drop("Mhm.") == "", "a lone \"Mhm.\" is dropped")
        check(drop(" Um, hmm... ") == "", "only fillers and punctuation is dropped")
        check(drop("...") == "", "punctuation alone is dropped")
        check(drop("Okay.") == "Okay.", "a short real word is kept")
        check(drop("Uh, call Mom.") == "Uh, call Mom.", "fillers next to real words are left for cleanup")
        check(drop("") == "", "empty stays empty")

        // Apple's engine writes small ordinals as digits ("took a 2nd", "in the 1st place"); prose spells them out.
        let ord = LiteText.spellOrdinals
        check(ord("It took maybe a 2nd to load.") == "It took maybe a second to load.", "\"a 2nd\" → \"a second\"")
        check(ord("Why would they in the 1st place?") == "Why would they in the first place?", "\"1st place\" → \"first place\"")
        check(ord("3rd time, 9th try") == "Third time, ninth try", "start of text is capitalized; 9th → ninth")
        check(ord("Meet me May 2nd at noon.") == "Meet me May 2nd at noon.", "a date after a month name keeps its digits")
        check(ord("on the 2nd of June") == "on the 2nd of June", "a date before \"of <month>\" keeps its digits")
        check(ord("the 21st century, 10th floor") == "the 21st century, 10th floor", "10th and up keep their digits")
        check(ord("version 2nd2") == "version 2nd2", "only whole words change")

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lite_text_test-\(getpid())")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("dictionary.txt")
        try! "clod -> Claude\n".write(to: file, atomically: true, encoding: .utf8)
        let dict = PersonalDictionary(fileURL: file)
        let cleaner = TextCleaner()
        let fixed = await LiteText.finish(raw: "Ask clod about it.", cleaner: cleaner, dictionary: dict, useAI: false)
        check(fixed == "Ask Claude about it.", "the word list fixes \"clod\" → \"Claude\" (got \"\(fixed)\")")
        let filler = await LiteText.finish(raw: "Mhm.", cleaner: cleaner, dictionary: dict, useAI: false)
        check(filler == "", "a filler-only dictation pastes nothing")
        try? FileManager.default.removeItem(at: dir)
        print(failed == 0 ? "ALL PASS" : "\(failed) FAILED")
        exit(failed == 0 ? 0 : 1)
    }
}
