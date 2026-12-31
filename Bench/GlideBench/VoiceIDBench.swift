import Foundation
import GlideCore

/// How well one voice is told from others, per length of the sentence. Learns from three clips, tests on the rest.
/// `--others`: a folder like LibriSpeech, speaker/chapter/clip.flac. `--own`: a folder with recordings of one person.
@MainActor
enum VoiceIDBench {
    static func run(own: String?, others: String) async {
        let id = SpeakerVerifierController.shared
        id.setEnabled(true)
        guard await id.downloadModelIfNeeded(progress: { print($0) }) else { return print("no model") }
        let root = URL(fileURLWithPath: others)
        var people: [[[Float]]] = []
        for speaker in (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
            let clips = files(speaker).prefix(11).compactMap(sound).filter { $0.count > 16_000 * 3 }
            if clips.count >= 5 { people.append(clips) }
        }
        let mine = own.map { files(URL(fileURLWithPath: $0)).compactMap(sound) } ?? []
        print("\(people.count) other voices, \(mine.count) recordings of one's own")
        if mine.count > OwnVoice.needed { await asInTheApp(mine, people) }
        let begin = Date()
        var count = 0
        func vector(_ clip: [Float]) async -> [Float] { count += 1; return await id.embedding(float16k: clip) ?? [] }
        func profile(_ clips: [[Float]]) async -> [Float] {
            var sum = [Float](repeating: 0, count: 256)
            for clip in clips { for (i, v) in await vector(clip).enumerated() { sum[i] += v } }
            return SpeakerVerifierController.l2Normalize(sum)
        }
        var profiles: [[Float]] = []
        for one in people { profiles.append(await profile(Array(one.prefix(3)))) }
        for seconds in [0.4, 0.55, 1, 2, 4] {
            let length = Int(16_000 * seconds)
            var same: [Float] = [], other: [Float] = [], me: [Float] = [], notMe: [Float] = []
            var tests: [(Int, [Float])] = []
            for (p, clips) in people.enumerated() {
                for clip in clips.dropFirst(3).prefix(5) where clip.count >= length + 8_000 { tests.append((p, await vector(Array(clip[8_000..<8_000 + length])))) }
            }
            for (p, v) in tests {
                for (q, known) in profiles.enumerated() {
                    let score = SpeakerVerifierController.cosineSimilarity(v, known)
                    if p == q { same.append(score) } else { other.append(score) }
                }
            }
            for (i, clip) in mine.enumerated() {
                let known = await profile(mine.enumerated().filter { $0.offset != i }.map(\.element).sorted { $0.count > $1.count }.prefix(3).map { Array($0.prefix(16_000 * 10)) })
                for start in stride(from: 4_000, to: clip.count - length, by: max(length, 16_000 * 2)) {
                    let part = Array(clip[start..<start + length])
                    guard FluidAudioSTT.rms(of: part) > 0.01 else { continue }
                    me.append(SpeakerVerifierController.cosineSimilarity(await vector(part), known))
                }
                if i == 0 { notMe = tests.map { SpeakerVerifierController.cosineSimilarity($0.1, known) } }
            }
            print("\(seconds) s")
            for threshold: Float in [0.2, 0.25, 0.3, 0.35, 0.4, 0.45, 0.5] {
                print(String(format: "  %.2f  right one heard %5.1f%%  others let in %5.1f%%   | own voice %5.1f%% of %d, others %5.1f%%", threshold,
                             part(same, threshold), part(other, threshold), part(me, threshold), me.count, part(notMe, threshold)))
            }
        }
        print(String(format: "%.1f ms per clip", Date().timeIntervalSince(begin) * 1000 / Double(max(1, count))))
    }

    /// Learns and judges with the same calls as the app: sentences of two seconds with quiet around them.
    private static func asInTheApp(_ mine: [[Float]], _ people: [[[Float]]]) async {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("voice-id-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let checker = SpeakerVerifierController(profilesURL: file)
        checker.setEnabled(true)
        guard await checker.enroll(samplesPCM16k: mine.prefix(OwnVoice.needed).map { SpeakerVerifierController.floatToInt16(Array(OwnVoice.speech(in: $0).prefix(160_000))) }) else { return print("could not learn the voice") }
        let quiet = [Float](repeating: 0.0003, count: 10_000)
        func pieces(_ clip: [Float]) -> [[Float]] { stride(from: 8_000, to: max(8_001, clip.count - 32_000), by: 48_000).map { quiet + Array(clip[$0..<min(clip.count, $0 + 32_000)]) + quiet } }
        var right = 0, of = 0, wrong = 0, others = 0
        for piece in mine.dropFirst(OwnVoice.needed).flatMap(pieces) where OwnVoice.speech(in: piece).count > 8_000 { of += 1; if await checker.isOwner(piece) == true { right += 1 } }
        for piece in people.flatMap({ $0.prefix(4) }).flatMap(pieces) { others += 1; if await checker.isOwner(piece) == true { wrong += 1 } }
        print("as in the app: own voice \(right) of \(of), others let in \(wrong) of \(others)")
    }

    /// Is his name understood? Every voice says it once; what is written instead is printed.
    static func name() async {
        guard #available(macOS 15.0, *), let voices = try? await LocalVoice.shared.voices().filter({ $0.hasPrefix("en_") || $0.hasPrefix("characters_") }) else { return }
        for line in ["Hey Pip, open my mail.", "Pip, what time is it?", "Hey Pip.", "Can you play some music, Pip?"] {
            var good = 0, wrong: [String] = []
            for voice in voices {
                var sound = [Float](repeating: 0, count: 6_000)
                guard let stream = try? await LocalVoice.shared.stream(line, voice: voice) else { continue }
                var whole: [Float] = []
                do { for try await frame in stream { whole += frame.samples } } catch { continue }
                sound += stride(from: 0, to: whole.count * 2 / 3 - 1, by: 1).map { whole[min(whole.count - 1, $0 * 3 / 2)] }
                sound += [Float](repeating: 0, count: 6_000)
                guard let text = try? await FluidAudioSTT.shared.transcribe(samples16k: sound).text else { continue }
                if CalledByName.isNamed(text) { good += 1 } else { wrong.append(text) }
            }
            print("\(line)  \(good) of \(good + wrong.count)   \(wrong.prefix(12))")
        }
    }

    private static func part(_ scores: [Float], _ threshold: Float) -> Double { 100 * Double(scores.count { $0 >= threshold }) / Double(max(1, scores.count)) }

    private static func files(_ folder: URL) -> [URL] {
        (FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? [])
            .filter { ["wav", "flac"].contains($0.pathExtension) }.sorted { $0.path < $1.path }
    }

    private static func sound(_ url: URL) -> [Float]? { FluidAudioSTT.samples(of: url) }
}
