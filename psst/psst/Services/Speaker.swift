//
//  Speaker.swift
//  psst
//

import AVFoundation
import os

// Reads nudges out loud when "speak reminders" is on.
final class Speaker {
    private let synthesizer = AVSpeechSynthesizer()

    func say(_ text: String) {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = Self.bestVoice
        Log.speech.debug("Speaking a nudge with \(utterance.voice?.identifier ?? "the default voice", privacy: .public)")
        synthesizer.speak(utterance)
    }

    // The highest-quality installed voice for your language (Premium > Enhanced > default).
    // Without this you get the compact default voice, which sounds robotic.
    private static var bestVoice: AVSpeechSynthesisVoice? {
        let language = AVSpeechSynthesisVoice.currentLanguageCode()
        let candidates = AVSpeechSynthesisVoice.speechVoices().filter {
            $0.language == language && !$0.voiceTraits.contains(.isNoveltyVoice)
        }
        return candidates.max { $0.quality.rawValue < $1.quality.rawValue }
            ?? AVSpeechSynthesisVoice(language: language)
    }
}
