import AppKit
import AVFoundation
import Foundation

/// Buddy's natural voice: Kokoro running locally (~/.buddy-voice). Starts on first use, falls back to the Mac voice.
@MainActor
final class NeuralVoice: NSObject, AVAudioPlayerDelegate {
    static let shared = NeuralVoice()
    static let port = 8788
    static let folder = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".buddy-voice")
    static var installed: Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent("venv/bin/python").path)
            && FileManager.default.fileExists(atPath: folder.appendingPathComponent("voices-v1.0.bin").path)
    }

    /// Friendly names for Kokoro's English voices (a = American, b = British; f/m = female/male).
    static let voices: [(id: String, name: String)] = [
        ("butler", "Butler (UK, Buddy's own)"), ("af_heart", "Heart (US, warm)"), ("af_bella", "Bella (US)"), ("af_nicole", "Nicole (US, soft)"), ("af_sarah", "Sarah (US)"),
        ("af_sky", "Sky (US)"), ("am_michael", "Michael (US)"), ("am_fenrir", "Fenrir (US)"), ("am_puck", "Puck (US)"),
        ("am_adam", "Adam (US)"), ("bf_emma", "Emma (UK)"), ("bf_isabella", "Isabella (UK)"), ("bm_george", "George (UK)"),
        ("bm_fable", "Fable (UK)"), ("bm_lewis", "Lewis (UK)"),
    ]
    static var voice: String {
        get { UserDefaults.standard.string(forKey: "neuralVoice") ?? "butler" }
        set { UserDefaults.standard.set(newValue, forKey: "neuralVoice") }
    }

    private var process: Process?
    private var player: AVAudioPlayer?

    private func ensureRunning() async -> Bool {
        if await ping() { return true }
        guard Self.installed else { return false }
        if process?.isRunning != true {
            let p = Process()
            p.executableURL = Self.folder.appendingPathComponent("venv/bin/python")
            p.arguments = [Self.folder.appendingPathComponent("server.py").path, String(Self.port)]
            p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
            guard (try? p.run()) != nil else { return false }
            process = p
        }
        for _ in 0..<160 { try? await Task.sleep(for: .milliseconds(250)); if await ping() { return true } }
        return false
    }

    private func ping() async -> Bool {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(Self.port)/")!); r.timeoutInterval = 1
        return (try? await URLSession.shared.data(for: r)).map { ($0.1 as? HTTPURLResponse)?.statusCode == 200 } ?? false
    }

    private var cache: [String: Data] = [:]

    /// Makes audio for lines Buddy will say soon (the greeting openers) so they play instantly.
    func prewarm(_ lines: [String]) async {
        for l in lines where cache[Self.voice + "|" + l] == nil {
            if let d = await audio(l) { cache[Self.voice + "|" + l] = d }
        }
    }

    /// WAV audio for the text, or nil if the neural voice isn't available.
    func audio(_ text: String, voice: String? = nil) async -> Data? {
        if let d = cache[(voice ?? Self.voice) + "|" + text] { return d }
        guard await ensureRunning() else { return nil }
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(Self.port)/tts")!)
        r.httpMethod = "POST"; r.timeoutInterval = 30
        r.httpBody = try? JSONSerialization.data(withJSONObject: ["text": SpeechText.normalize(text), "voice": voice ?? Self.voice])
        guard let (d, resp) = try? await URLSession.shared.data(for: r), (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return d
    }

    private var speaking: Task<Void, Never>?

    /// Speaks with Kokoro, a sentence at a time so it starts quickly; returns false if it couldn't
    /// (the caller falls back to the Mac voice).
    func speak(_ text: String, voice: String? = nil) async -> Bool {
        stop()
        var parts: [String] = []
        text.enumerateSubstrings(in: text.startIndex..., options: .bySentences) { s, _, _, _ in
            if let s = s?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty { parts.append(s) }
        }
        if parts.isEmpty { return true }
        guard let first = await audio(parts[0], voice: voice), let p = try? AVAudioPlayer(data: first) else { return false }
        player = p; p.play()
        let rest = Array(parts.dropFirst())
        speaking = Task { [weak self] in
            var next: Task<Data?, Never>? = rest.first.map { s in Task { await self?.audio(s, voice: voice) } }
            for i in rest.indices {
                guard let data = await next?.value else { return }
                next = i + 1 < rest.count ? Task { [rest] in await self?.audio(rest[i + 1], voice: voice) } : nil
                while self?.player?.isPlaying == true { try? await Task.sleep(for: .milliseconds(50)) }
                if Task.isCancelled { return }
                guard let p = try? AVAudioPlayer(data: data) else { return }
                self?.player = p; p.play()
            }
        }
        return true
    }

    /// Reads a long text like a person would: sentence by sentence with a short breath between sentences and a
    /// longer one between paragraphs, fetching the next two sentences while the current one plays.
    /// Returns when finished or stopped; false if the neural voice isn't available (the Mac voice is used instead).
    func speakLong(_ raw: String) async -> Bool {
        stop()
        // Say dates, times, numbers and titles the way a person would before splitting into sentences
        // (so "Mr." or "4.7.2026" don't cut a sentence in two).
        let text = SpeechText.normalize(raw)
        var parts: [(String, Bool)] = []   // (sentence, ends a paragraph)
        for para in text.components(separatedBy: "\n\n") {
            var sents: [String] = []
            para.enumerateSubstrings(in: para.startIndex..., options: .bySentences) { s, _, _, _ in
                if let s = s?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty { sents.append(s) }
            }
            // Very short fragments ("Fig. 2.") sound choppy alone: join them to the next sentence.
            var merged: [String] = []
            for x in sents { if let l = merged.last, l.count < 25 { merged[merged.count - 1] = l + " " + x } else { merged.append(x) } }
            // Kokoro reads up to ~2000 characters; split overly long sentences at commas/semicolons.
            for m in merged {
                if m.count <= 400 { parts.append((m, false)); continue }
                var cur = ""
                for piece in m.split(separator: ",", omittingEmptySubsequences: false) {
                    if cur.count + piece.count > 380, !cur.isEmpty { parts.append((cur + ",", false)); cur = "" }
                    cur += (cur.isEmpty ? "" : ",") + piece
                }
                if !cur.isEmpty { parts.append((cur, false)) }
            }
            // Pieces still too long (no commas, e.g. a cover page or contents list): split at word boundaries.
            var fixed: [(String, Bool)] = []
            for (t, e) in parts {
                if t.count <= 260 { fixed.append((t, e)); continue }
                var cur = ""
                for w in t.split(separator: " ") {
                    if cur.count + w.count > 220, !cur.isEmpty { fixed.append((cur, false)); cur = "" }
                    cur += (cur.isEmpty ? "" : " ") + w
                }
                if !cur.isEmpty { fixed.append((cur, e)) }
            }
            parts = fixed
            if !parts.isEmpty { parts[parts.count - 1].1 = true }
        }
        guard !parts.isEmpty else { return true }
        // Start talking fast: make the first piece short (up to the first comma), since its audio is what you wait for.
        if parts[0].0.count > 90, let c = parts[0].0.firstIndex(of: ","), parts[0].0.distance(from: parts[0].0.startIndex, to: c) > 15 {
            let head = String(parts[0].0[...c]), tail = String(parts[0].0[parts[0].0.index(after: c)...]).trimmingCharacters(in: .whitespaces)
            parts[0].0 = tail
            parts.insert((head, false), at: 0)
        }
        guard await ensureRunning() else {
            let synth = NSSpeechSynthesizer()
            synth.startSpeaking(text)
            while synth.isSpeaking { try? await Task.sleep(for: .milliseconds(200)) }
            return false
        }
        let task = Task { [weak self] in
            var ahead: [Int: Task<Data?, Never>] = [:]
            func fetch(_ i: Int) { if i < parts.count, ahead[i] == nil { ahead[i] = Task { await self?.audio(parts[i].0) } } }
            fetch(0)
            for i in parts.indices {
                let data = await ahead[i]?.value
                ahead[i] = nil
                fetch(i + 1)
                guard let data else { continue }
                while self?.player?.isPlaying == true { try? await Task.sleep(for: .milliseconds(30)) }
                if Task.isCancelled { return }
                try? await Task.sleep(for: .milliseconds(i == 0 ? 0 : parts[i - 1].1 ? 420 : 140))
                if Task.isCancelled { return }
                guard let p = try? AVAudioPlayer(data: data) else { continue }
                self?.player = p; p.play()
            }
            while self?.player?.isPlaying == true, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(50)) }
        }
        speaking = task
        await task.value
        return true
    }

    func stop() { speaking?.cancel(); speaking = nil; player?.stop() }
    func shutdown() { process?.terminate() }
}
