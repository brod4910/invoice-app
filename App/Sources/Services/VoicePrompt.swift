import AVFoundation

/// Speaks the recorder's questions out loud ("Who is the client?") before listening.
/// Plays the recorded voice clip bundled with the app (made with scripts/generate-voice-prompts.py);
/// if a clip is missing, the phone's own voice says the text instead.
@MainActor
final class VoicePrompt: NSObject, AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
    private var synthesizer: AVSpeechSynthesizer?
    private var player: AVAudioPlayer?
    private var finished: CheckedContinuation<Void, Never>?

    /// Says `text` (or plays the bundled `clip`.mp3 of it) and returns when it has finished,
    /// so the recording doesn't pick up the prompt.
    func say(_ text: String, clip: String? = nil) async {
        stop()
        // Switching the audio session can block for a moment, so keep it off the main thread.
        // Same audio mode the guided recorder uses, so nothing switches between question and answer.
        await Task.detached(priority: .userInitiated) {
            try? AudioRecorder.setSpokenPromptMode()
            try? AVAudioSession.sharedInstance().setActive(true)
        }.value
        if let clip, await play(clip, withExtension: "mp3") { return }
        if let clip { print("VoicePrompt: no playable \(clip).mp3 in the app, using the phone's voice") }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: "en-US")
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 0.9
        // A fresh synthesizer each time: a reused one can go quiet after the audio session changes.
        let speaker = AVSpeechSynthesizer()
        speaker.delegate = self
        synthesizer = speaker
        await withCheckedContinuation { continuation in
            finished = continuation
            speaker.speak(utterance)
        }
    }

    /// A soft chime (bundled chime.wav, made by scripts/generate-chime.py) that says "listening now".
    /// Returns once it has finished, so the recording doesn't pick it up.
    func chime() async {
        stop()
        await Task.detached(priority: .userInitiated) {
            try? AudioRecorder.setSpokenPromptMode()
            try? AVAudioSession.sharedInstance().setActive(true)
        }.value
        _ = await play("chime", withExtension: "wav")
    }

    /// Plays a bundled sound to the end. False if it's missing or can't be played.
    private func play(_ name: String, withExtension ext: String) async -> Bool {
        guard let url = Bundle.main.url(forResource: name, withExtension: ext),
              let clipPlayer = try? AVAudioPlayer(contentsOf: url) else { return false }
        clipPlayer.delegate = self
        player = clipPlayer
        await withCheckedContinuation { continuation in
            finished = continuation
            if !clipPlayer.play() { stop() }
        }
        return true
    }

    func stop() {
        if let synthesizer, synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }
        player?.stop()
        player = nil
        finished?.resume()
        finished = nil
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in self.finished?.resume(); self.finished = nil }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in self.finished?.resume(); self.finished = nil }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        Task { @MainActor in self.finished?.resume(); self.finished = nil }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in self.finished?.resume(); self.finished = nil }
    }
}
