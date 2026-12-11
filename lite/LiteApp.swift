import Cocoa
import AVFoundation
import os
import Darwin

/// Verbaline Lite: hold fn to talk, double-tap fn for hands-free, Esc cancels. Apple's built-in speech engine,
/// AI cleanup, paste at the cursor, music turned down while you talk. A 4-item menu bar menu; no windows.
@main
final class LiteApp: NSObject, NSApplicationDelegate, NSMenuDelegate {
    static func main() {
        #if VERBALINE_TESTING
        if CommandLine.arguments.count >= 4, CommandLine.arguments[1] == "--bench" {
            LiteBench.run(manifest: CommandLine.arguments[2], out: CommandLine.arguments[3]); return
        }
        #endif
        let app = NSApplication.shared
        let delegate = LiteApp()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }

    static let supportDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Verbaline", isDirectory: true)   // shares full Verbaline's word list
    static let fullVerbalineIDs: Set<String> = ["local.verbaline.app"]

    private enum Mode { case idle, pressed, awaitingSecondTap, pushToTalk, handsFree, processing }
    private var mode: Mode = .idle { didSet { fn.swallowEscape = isRecording; updateIcon() } }
    private var isRecording: Bool { [.pressed, .awaitingSecondTap, .pushToTalk, .handsFree].contains(mode) }

    private let fn = FnKeyMonitor()
    private let recorder = AudioRecorder()
    private let ducker = MusicDucker()
    private let cleaner = TextCleaner()
    private let transcriber = AppleTranscriber()
    private lazy var dictionary: PersonalDictionary = {
        try? FileManager.default.createDirectory(at: Self.supportDir, withIntermediateDirectories: true)
        return PersonalDictionary(fileURL: Self.supportDir.appendingPathComponent("dictionary.txt"))
    }()
    private let pill = LitePill()
    private var statusItem: NSStatusItem!
    private let defaults = UserDefaults.standard

    private let tapMax: TimeInterval = 0.40           // press shorter than this = a tap
    private let doubleTapWindow: TimeInterval = 0.50  // time allowed between the two taps
    private let maxRecording: TimeInterval = 900      // 15 min: room for a long brain dump
    /// Every recording is saved here before it is turned into text, so a failed paste or engine error never loses it.
    static var lastRecordingURL: URL { supportDir.appendingPathComponent("Lite last recording.wav") }
    private var lastText: String?
    /// The live session for the recording in progress (nil with music on, or if the engine wasn't ready).
    /// Touched from the audio thread too, so it sits behind a lock.
    private let live = LiveSlot()
    private var fnDownAt: TimeInterval = 0
    private var swallowNextFnUp = false
    private var musicDuringRecording = false
    private var songTap: LiteSongTap?   // what the Mac plays, recorded while music is on the speakers (lyric removal)
    private var holdTimer: Timer?, tapTimer: Timer?, maxTimer: Timer?

    private var enabled: Bool {
        get { defaults.object(forKey: "enabled") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "enabled") }
    }
    /// How loud music stays while you talk: 0.7, 0.5, 0.25, or 0 (mute).
    private var musicLevel: Float {
        get { defaults.object(forKey: "musicLevel") as? Float ?? 0.5 }
        set { defaults.set(newValue, forKey: "musicLevel"); ducker.level = newValue; ducker.headphoneLevel = newValue }
    }

    // MARK: - Start-up

    func applicationDidFinishLaunching(_ notification: Notification) {
        ducker.level = musicLevel; ducker.headphoneLevel = musicLevel
        ducker.recoverAfterCrash()
        recorder.noiseReduction = false
        recorder.preferBuiltInMic = true
        recorder.onLevel = { [weak self] level in self?.pill.level(level) }
        recorder.onSamples = { [live] chunk in live.feed(chunk) }
        fn.onFnDown = { [weak self] in self?.handleFnDown() }
        fn.onFnUp = { [weak self] in self?.handleFnUp() }
        fn.onKeyWhileFnHeld = { [weak self] in self?.handleKeyWhileFnHeld() }
        fn.onEscape = { [weak self] in self?.handleEscape() }
        setupMenu()
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined { AVCaptureDevice.requestAccess(for: .audio) { _ in } }
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        startKeyMonitorWhenAllowed()
        Task { try? await transcriber.prepare() }   // installs/warms Apple's English speech files
        if NSWorkspace.shared.runningApplications.contains(where: { Self.fullVerbalineIDs.contains($0.bundleIdentifier ?? "") }) {
            pill.flash("Full Verbaline is also running — quit one", seconds: 4)
        }
    }

    func applicationWillTerminate(_ notification: Notification) { ducker.restoreNow() }

    private func startKeyMonitorWhenAllowed() {
        if fn.start() { return }
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            if self.fn.start() { timer.invalidate(); self.pill.flash("fn key ready", seconds: 1.5) }
        }
    }

    // MARK: - fn gestures

    private func handleFnDown() {
        guard enabled else { return }
        switch mode {
        case .idle:
            guard beginRecording() else { return }
            mode = .pressed
            fnDownAt = ProcessInfo.processInfo.systemUptime
            announceListening()
            holdTimer = Timer.scheduledTimer(withTimeInterval: tapMax, repeats: false) { [weak self] _ in
                guard let self, self.mode == .pressed else { return }
                self.mode = .pushToTalk
            }
        case .awaitingSecondTap:
            tapTimer?.invalidate()
            mode = .handsFree
            swallowNextFnUp = true
        case .handsFree:
            swallowNextFnUp = true
            finishRecording()
        case .processing:
            play("Bottle")
        case .pressed, .pushToTalk:
            break
        }
    }

    private func handleFnUp() {
        if swallowNextFnUp { swallowNextFnUp = false; return }
        let held = ProcessInfo.processInfo.systemUptime - fnDownAt
        switch mode {
        case .pressed where held < tapMax:
            holdTimer?.invalidate()
            mode = .awaitingSecondTap
            tapTimer = Timer.scheduledTimer(withTimeInterval: doubleTapWindow, repeats: false) { [weak self] _ in
                guard let self, self.mode == .awaitingSecondTap else { return }
                self.cancelRecording(showMessage: false)   // a single tap: ignore it
            }
        case .pressed, .pushToTalk:
            finishRecording()
        default:
            break
        }
    }

    private func handleKeyWhileFnHeld() {
        // fn+arrow, fn+delete…: a shortcut, not dictation.
        if mode == .pressed { cancelRecording(showMessage: false) }
    }

    private func handleEscape() {
        if isRecording { cancelRecording(showMessage: true) }
    }

    // MARK: - Recording

    private func beginRecording() -> Bool {
        copyNext = false   // a dictation always pastes, even if an earlier Copy Last Dictation never finished
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: break
        case .notDetermined: AVCaptureDevice.requestAccess(for: .audio) { _ in }; return false
        default: pill.flash("Microphone access is off (System Settings › Privacy)", seconds: 3); return false
        }
        // Music is checked first (before our own chime, which would count as "playing"): with music on, the music
        // filter needs the whole recording, so no live session is started at all.
        musicDuringRecording = MusicDucker.speakersArePlaying()
        if !musicDuringRecording {
            live.put(transcriber.startLive(sampleRate: AudioRecorder.sampleRate))   // before the mic starts, so no audio is missed
        } else {
            let tap = LiteSongTap(); tap.start(); songTap = tap   // the clean song, to tell its lyrics from your words
            if let why = tap.failed { LiteDictation.log.error("couldn't record the Mac's sound (\(why, privacy: .public)), using the music filter") }
        }
        do { try recorder.start(); return true }
        catch { live.take()?.cancel(); _ = songTap?.stop(); songTap = nil; pill.flash("Mic error: \(error.localizedDescription)", seconds: 3); return false }
    }

    private func announceListening() {
        pill.show(.listening)
        let headphonesWerePlaying = MusicDucker.headphonesArePlaying()
        play("Tink")
        DispatchQueue.main.asyncAfter(deadline: .now() + tapMax + 0.02) { [weak self] in
            guard let self, self.mode == .pushToTalk || self.mode == .handsFree else { return }
            self.ducker.duck(headphonesWerePlaying: headphonesWerePlaying)
        }
        maxTimer?.invalidate()
        maxTimer = Timer.scheduledTimer(withTimeInterval: maxRecording, repeats: false) { [weak self] _ in
            guard let self, self.mode == .pushToTalk || self.mode == .handsFree else { return }
            self.finishRecording()
        }
    }

    private func invalidateTimers() { holdTimer?.invalidate(); tapTimer?.invalidate(); maxTimer?.invalidate() }

    private func cancelRecording(showMessage: Bool) {
        invalidateTimers()
        _ = recorder.stop()
        live.take()?.cancel()
        _ = songTap?.stop(); songTap = nil
        ducker.restore()
        musicDuringRecording = false
        swallowNextFnUp = false
        mode = .idle
        if showMessage { pill.flash("Cancelled", seconds: 0.9) } else { pill.hide() }
        releaseMemory()
    }

    private var releasedAt = Date()

    private func finishRecording() {
        releasedAt = Date()
        invalidateTimers()
        let micStartedAt = recorder.firstBufferAt
        let samples = recorder.stop()
        let session = live.take()
        var song: LiteDictation.Song?
        if let tap = songTap, let rec = tap.stop(), let micStartedAt {
            song = LiteDictation.Song(samples: rec.samples, offset: rec.startedAt - micStartedAt)
        }
        songTap = nil
        ducker.restore()
        let music = musicDuringRecording
        musicDuringRecording = false
        guard Double(samples.count) / AudioRecorder.sampleRate >= 0.3 else { session?.cancel(); mode = .idle; pill.hide(); return }
        mode = .processing
        play("Pop")
        pill.show(.working)
        lastText = nil
        Self.save(samples)
        transcribeAndDeliver(samples, music: music, song: song, live: session)
    }

    private var job = 0   // which dictation is current, so a late result from a timed-out one is ignored

    private func transcribeAndDeliver(_ samples: [Float], music: Bool, song: LiteDictation.Song? = nil,
                                      live session: AppleTranscriber.LiveSession? = nil) {
        job += 1
        let myJob = job
        // Watchdog: never leave you looking at the spinner. The recording is already saved.
        let limit = 15 + Double(samples.count) / AudioRecorder.sampleRate * (song == nil ? 0.1 : 0.2)   // song = two engine passes
        DispatchQueue.main.asyncAfter(deadline: .now() + limit) { [weak self] in
            guard let self, self.job == myJob, self.mode == .processing else { return }
            self.job += 1
            self.mode = .idle
            LiteDictation.log.error("watchdog: no text after \(limit, format: .fixed(precision: 0), privacy: .public) s, gave up")
            self.play("LiteNothing", volume: 0.5)
            self.pill.flash("Took too long. Saved: menu › Copy Last Dictation", seconds: 4)
        }
        Task { [weak self] in
            guard let self else { return }
            // Live first (most of the text is already done); if it fails, the whole recording is done the usual way.
            if let session, !music {
                do {
                    let text = try await LiteDictation.finishLive(session, samples: samples, cleaner: self.cleaner, dictionary: self.dictionary)
                    await MainActor.run { if self.job == myJob { self.deliver(text) } }
                    return
                } catch {
                    LiteDictation.log.error("live transcription failed (\(error.localizedDescription, privacy: .public)), redoing the whole recording")
                }
            }
            let text: String
            do { text = try await LiteDictation.transcribe(samples, music: music, song: song, transcriber: self.transcriber,
                                                           cleaner: self.cleaner, dictionary: self.dictionary) }
            catch {
                LiteDictation.log.error("speech engine error: \(error.localizedDescription, privacy: .public)")
                await MainActor.run { guard self.job == myJob else { return }; self.mode = .idle; self.play("LiteNothing", volume: 0.5); self.pill.flash("Couldn't turn that into text. Saved: menu › Copy Last Dictation", seconds: 4); self.releaseMemory() }
                return
            }
            await MainActor.run { if self.job == myJob { self.deliver(text) } }
        }
    }

    /// Gives memory freed by the last recording back to macOS (otherwise a long talk leaves Lite tens of MB bigger).
    private func releaseMemory() {
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1) { _ = malloc_zone_pressure_relief(nil, 0) }
    }

    private var copyNext = false   // the menu's Copy Last Dictation: the next result goes to the clipboard, not pasted

    private func deliver(_ text: String) {
        mode = .idle
        defer { releaseMemory() }
        let copyOnly = copyNext; copyNext = false
        guard !text.isEmpty else { play("LiteNothing", volume: 0.5); pill.flash("Didn't catch any words — try a bit louder", seconds: 2.5); return }
        lastText = text
        if copyOnly { TextInserter.copyToClipboard(text); pill.flash("Copied — ⌘V to paste", seconds: 1.5); return }
        let result = TextInserter.insertReporting(text)
        LiteDictation.log.notice("fn let go -> pasted in \(Date().timeIntervalSince(self.releasedAt), format: .fixed(precision: 2), privacy: .public) s")
        LiteDictation.log.notice("paste result: \(String(describing: result), privacy: .public)")
        switch result {
        case .pasted: pill.hide()
        case .copiedNoTextBox: pill.flash("Copied — no text box selected", seconds: 2)
        case .copiedNoAccessibility: pill.flash("Copied — turn on Accessibility for Verbaline Lite", seconds: 3)
        }
    }

    /// Writes the recording (16 kHz, 16-bit) to `lastRecordingURL`. 10 minutes is about 19 MB; each one replaces the last.
    static func save(_ samples: [Float]) {
        guard let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: AudioRecorder.sampleRate, channels: 1, interleaved: false)
        else { return }
        try? FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: lastRecordingURL)
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: AudioRecorder.sampleRate,
                                       AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false]
        do {
            let file = try AVAudioFile(forWriting: lastRecordingURL, settings: settings)
            // Written one second at a time, so a 10-minute talk never needs a second full copy in memory.
            let step = Int(AudioRecorder.sampleRate)
            guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(step)) else { return }
            try samples.withUnsafeBufferPointer { all in
                var start = 0
                while start < all.count {
                    let n = min(step, all.count - start)
                    buf.floatChannelData![0].update(from: all.baseAddress! + start, count: n)
                    buf.frameLength = AVAudioFrameCount(n)
                    try file.write(from: buf)
                    start += n
                }
            }
        } catch { LiteDictation.log.error("could not save the recording: \(error.localizedDescription, privacy: .public)") }
    }

    /// Menu: paste the last text again, or, if it never became text, turn the saved recording into text now.
    @objc private func pasteLast() {
        guard mode == .idle else { return }
        copyNext = true
        if let text = lastText, !text.isEmpty { deliver(text); return }
        guard let f = try? AVAudioFile(forReading: Self.lastRecordingURL),
              let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length)),
              (try? f.read(into: b)) != nil, let ch = b.floatChannelData else { copyNext = false; pill.flash("No saved recording", seconds: 2); return }
        let samples = Array(UnsafeBufferPointer(start: ch[0], count: Int(b.frameLength)))
        mode = .processing
        pill.show(.working)
        releasedAt = Date()
        transcribeAndDeliver(samples, music: false)
    }

    /// System sounds play at 0.4; "LiteNothing" plays at 0.5 (half as loud as when picked; asked for quieter 2026-11-23).
    private func play(_ name: String, volume: Float = 0.4) {
        guard let sound = NSSound(named: NSSound.Name(name)) else { return }
        sound.volume = volume
        sound.play()
    }

    // MARK: - Menu (5 items)

    private func setupMenu() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.autoenablesItems = false   // so "Copy Last Dictation" can be greyed out when there is nothing saved
        menu.delegate = self
        statusItem.menu = menu
        updateIcon()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let on = NSMenuItem(title: "Dictation On", action: #selector(toggleEnabled), keyEquivalent: "")
        on.target = self; on.state = enabled ? .on : .off
        menu.addItem(on)

        let music = NSMenuItem(title: "Music While Talking", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for (title, value) in [("70%", Float(0.7)), ("50%", Float(0.5)), ("25%", Float(0.25)), ("Mute", Float(0))] {
            let item = NSMenuItem(title: title, action: #selector(setMusic(_:)), keyEquivalent: "")
            item.target = self; item.representedObject = value
            item.state = abs(musicLevel - value) < 0.01 ? .on : .off
            sub.addItem(item)
        }
        music.submenu = sub
        menu.addItem(music)

        let last = NSMenuItem(title: "Copy Last Dictation", action: #selector(pasteLast), keyEquivalent: "")
        last.target = self
        last.isEnabled = mode == .idle && (lastText != nil || FileManager.default.fileExists(atPath: Self.lastRecordingURL.path))
        menu.addItem(last)

        let words = NSMenuItem(title: "Edit Word List…", action: #selector(editWords), keyEquivalent: "")
        words.target = self
        menu.addItem(words)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Verbaline Lite", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    @objc private func toggleEnabled() {
        enabled.toggle()
        if !enabled && isRecording { cancelRecording(showMessage: false) }
        updateIcon()
    }
    @objc private func setMusic(_ sender: NSMenuItem) { if let v = sender.representedObject as? Float { musicLevel = v } }
    @objc private func editWords() { _ = dictionary.terms; NSWorkspace.shared.open(dictionary.fileURL) }

    private func updateIcon() {
        guard let button = statusItem?.button else { return }
        button.image = LiteBarIcon.image(!enabled ? .off : (isRecording ? .recording : .ready))
    }
}

/// One dictation, audio in → text out. Shared by the app and the `--bench` test so they can't drift apart.
enum LiteDictation {
    // AI cleanup is OFF by default (2026-11-23): it changed 0 of 270 test dictations, but loading Apple's model
    // grows a system helper by ~190 MB and can add up to 3 s of waiting. The rule-based cleanup (fillers etc.) still runs.
    /// The live path: the session already heard the recording while you talked; finish it and tidy the text.
    static func finishLive(_ session: AppleTranscriber.LiveSession, samples: [Float], cleaner: TextCleaner,
                           dictionary: PersonalDictionary, useAI: Bool = false) async throws -> String {
        let secs = Double(samples.count) / AudioRecorder.sampleRate
        let t0 = Date()
        let raw = try await session.finish(audioSeconds: secs)
        let engineSecs = Date().timeIntervalSince(t0)
        let text = await LiteText.finish(raw: raw, cleaner: cleaner, dictionary: dictionary, useAI: useAI)
        log.notice("live: recording \(secs, format: .fixed(precision: 1), privacy: .public) s, last bit took \(engineSecs, format: .fixed(precision: 2), privacy: .public) s, heard \(raw.count, privacy: .public) characters, after cleanup \(text.count, privacy: .public)")
        return text
    }

    /// Numbers only (lengths, levels), never your words. Read with: log show --predicate 'subsystem == "local.verbaline.lite"' --info
    static let log = Logger(subsystem: "local.verbaline.lite", category: "dictation")
    /// With music on the speakers, only the voiced parts go to Apple's engine (the music filter), so song lyrics
    /// aren't typed. Otherwise the engine gets the whole recording: the voice filter blanked 4 of 102 whispered
    /// test clips that Apple's engine heard fine on its own, and its near-silence fillers are dropped afterwards.
    /// What the Mac played during the recording (16 kHz mono) and when it started, in seconds after the mic started.
    struct Song { let samples: [Float]; let offset: Double }

    static func transcribe(_ samples: [Float], music: Bool, song: Song? = nil, transcriber: AppleTranscriber,
                           cleaner: TextCleaner, dictionary: PersonalDictionary, useAI: Bool = false) async throws -> String {
        var audio = samples
        let secs = Double(samples.count) / AudioRecorder.sampleRate
        let peak = samples.reduce(Float(0)) { max($0, abs($1)) }
        let peakDB = 20 * log10(Double(max(peak, 1e-9)))
        if music, let song, !LiteSongTap.isSilent(song.samples) {
            // Lyric removal: the whole mic recording (no music filter, so quiet words survive), minus the words the
            // song sang at the same moment.
            let raw = try await removeLyrics(mic: samples, song: song, transcriber: transcriber)
            let text = await LiteText.finish(raw: raw, cleaner: cleaner, dictionary: dictionary, useAI: useAI)
            log.notice("recording \(secs, format: .fixed(precision: 1), privacy: .public) s, peak \(peakDB, format: .fixed(precision: 0), privacy: .public) dB, music ON, lyric removal: kept \(raw.count, privacy: .public) characters, after cleanup \(text.count, privacy: .public)")
            return text
        }
        if music {
            if song != nil { log.notice("the Mac's sound came back silent (System Audio Recording off?), using the music filter") }
            let gate = SpeechGate.process(samples, sampleRate: AudioRecorder.sampleRate, params: SpeechGate.musicParams)
            log.notice("recording \(secs, format: .fixed(precision: 1), privacy: .public) s, peak \(peakDB, format: .fixed(precision: 0), privacy: .public) dB, music ON, music filter kept \(gate.outputSeconds, format: .fixed(precision: 1), privacy: .public) s")
            guard gate.hasSpeech else { log.notice("music filter found no voice -> nothing typed"); return "" }
            audio = gate.samples
        } else {
            log.notice("recording \(secs, format: .fixed(precision: 1), privacy: .public) s, peak \(peakDB, format: .fixed(precision: 0), privacy: .public) dB, music off")
        }
        let raw = try await transcriber.transcribe(samples: audio, sampleRate: AudioRecorder.sampleRate)
        let text = await LiteText.finish(raw: raw, cleaner: cleaner, dictionary: dictionary, useAI: useAI)
        log.notice("speech engine heard \(raw.count, privacy: .public) characters, after cleanup \(text.count, privacy: .public)")
        return text
    }

    /// Mic words minus the song's words at the same moment (raw text, before cleanup).
    static func removeLyrics(mic: [Float], song: Song, transcriber: AppleTranscriber) async throws -> String {
        let t0 = Date()
        let rate = AudioRecorder.sampleRate
        let micWords = try await transcriber.transcribeWords(samples: mic, sampleRate: rate)
            .map { LiteEcho.TimedWord(text: $0.text, start: $0.start, end: $0.end) }
        let songWords = try await transcriber.transcribeWords(samples: song.samples, sampleRate: 16_000)
            .map { LiteEcho.TimedWord(text: $0.text, start: $0.start + song.offset, end: $0.end + song.offset) }
        let kept = LiteEcho.removeSong(mic: micWords, song: songWords)
        #if VERBALINE_TESTING
        if let dump = ProcessInfo.processInfo.environment["LITE_ECHO_DUMP"] {   // one JSON line per clip, for tuning LiteEcho
            func arr(_ w: [LiteEcho.TimedWord]) -> [[Any]] { w.map { [$0.text, $0.start, $0.end] } }
            let line = String(data: try! JSONSerialization.data(withJSONObject: ["mic": arr(micWords), "song": arr(songWords)]), encoding: .utf8)! + "\n"
            if let h = FileHandle(forWritingAtPath: dump) { h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); h.closeFile() }
            else { try? line.write(toFile: dump, atomically: true, encoding: .utf8) }
        }
        if ProcessInfo.processInfo.environment["LITE_ECHO_DEBUG"] != nil {
            func show(_ w: [LiteEcho.TimedWord]) -> String { w.map { "\($0.text)@\(String(format: "%.1f-%.1f", $0.start, $0.end))" }.joined(separator: " ") }
            FileHandle.standardError.write("MIC:  \(show(micWords))\nSONG: \(show(songWords))\nKEPT: \(kept)\n\n".data(using: .utf8)!)
        }
        #endif
        let keptCount = kept.split(separator: " ").count
        log.notice("lyric removal: mic \(micWords.count, privacy: .public) words, song \(songWords.count, privacy: .public) words, kept \(keptCount, privacy: .public), song started \(song.offset, format: .fixed(precision: 2), privacy: .public) s after mic, took \(Date().timeIntervalSince(t0), format: .fixed(precision: 2), privacy: .public) s")
        return kept
    }
}

#if VERBALINE_TESTING
/// `Verbaline Lite --bench <manifest.json> <out.jsonl>`: runs each clip through LiteDictation (raw text, no AI
/// cleanup, so it scores like the other engines). Set LITE_AI=1 to include the AI cleanup.
enum LiteBench {
    static func run(manifest: String, out: String) {
        let done = DispatchSemaphore(value: 0)
        Task {
            let man = try! JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: manifest))) as! [[String: Any]]
            let t = AppleTranscriber(), c = TextCleaner()
            let d = PersonalDictionary(fileURL: LiteApp.supportDir.appendingPathComponent("dictionary.txt"))
            FileHandle.standardError.write("footprint at start: \(footprintMB()) MB\n".data(using: .utf8)!)
            try? await t.prepare()
            FileHandle.standardError.write("footprint after speech engine ready: \(footprintMB()) MB\n".data(using: .utf8)!)
            let ai = ProcessInfo.processInfo.environment["LITE_AI"] != nil
            var lines = ""
            for m in man {
                let file = m["file"] as! String
                let f = try! AVAudioFile(forReading: URL(fileURLWithPath: file))
                let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length))!
                try! f.read(into: b)
                let s = Array(UnsafeBufferPointer(start: b.floatChannelData![0], count: Int(b.frameLength)))
                var t0 = Date()
                var hyp = ""
                if let paceText = ProcessInfo.processInfo.environment["LITE_LIVE"], let pace = Double(paceText),
                   let session = t.startLive(sampleRate: AudioRecorder.sampleRate) {
                    // Live: feed 0.1 s pieces like the mic does (pace 1 = real time, 20 = twenty times faster),
                    // then time only what's left after "letting go".
                    let step = Int(AudioRecorder.sampleRate / 10)
                    for i in stride(from: 0, to: s.count, by: step) {
                        session.feed(Array(s[i..<min(i + step, s.count)]))
                        try? await Task.sleep(nanoseconds: UInt64(100_000_000 / pace))
                    }
                    t0 = Date()
                    hyp = (try? await LiteDictation.finishLive(session, samples: s, cleaner: c, dictionary: d, useAI: ai)) ?? ""
                } else if let songFile = m["song"] as? String, songFile.isEmpty {
                    // Same mix through the old music filter, for comparison.
                    hyp = (try? await LiteDictation.transcribe(s, music: true, transcriber: t, cleaner: c, dictionary: d, useAI: ai)) ?? ""
                } else if let songFile = m["song"] as? String {
                    // Lyric removal test: `file` is voice + song as the mic would hear it, `song` is the clean song.
                    let sf = try! AVAudioFile(forReading: URL(fileURLWithPath: songFile))
                    let sb = AVAudioPCMBuffer(pcmFormat: sf.processingFormat, frameCapacity: AVAudioFrameCount(sf.length))!
                    try! sf.read(into: sb)
                    let song = LiteDictation.Song(samples: Array(UnsafeBufferPointer(start: sb.floatChannelData![0], count: Int(sb.frameLength))),
                                                  offset: m["offset"] as? Double ?? 0)
                    hyp = (try? await LiteDictation.transcribe(s, music: true, song: song, transcriber: t, cleaner: c, dictionary: d, useAI: ai)) ?? ""
                } else {
                    hyp = (try? await LiteDictation.transcribe(s, music: false, transcriber: t, cleaner: c, dictionary: d, useAI: ai)) ?? ""
                }
                let row: [String: Any] = ["file": file, "hyp": hyp, "secs": Date().timeIntervalSince(t0)]
                lines += String(data: try! JSONSerialization.data(withJSONObject: row), encoding: .utf8)! + "\n"
            }
            try! lines.write(toFile: out, atomically: true, encoding: .utf8)
            FileHandle.standardError.write("footprint after all clips: \(footprintMB()) MB\n".data(using: .utf8)!)
            done.signal()
        }
        done.wait()
    }
    static func footprintMB() -> Int {
        var info = task_vm_info_data_t()
        var n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n) } }
        return Int(info.phys_footprint / 1_048_576)
    }
}
#endif

/// Holds the live session behind a lock: the recorder's audio thread feeds it while the main thread starts and ends it.
final class LiveSlot: @unchecked Sendable {
    private let lock = NSLock()
    private var session: AppleTranscriber.LiveSession?
    func put(_ s: AppleTranscriber.LiveSession?) { lock.withLock { session = s } }
    func take() -> AppleTranscriber.LiveSession? { lock.withLock { defer { session = nil }; return session } }
    func feed(_ chunk: [Float]) { lock.withLock { session }?.feed(chunk) }
}
