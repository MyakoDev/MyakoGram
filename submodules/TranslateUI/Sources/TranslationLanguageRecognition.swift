import Foundation
import NaturalLanguage

@available(iOS 12.0, *)
public func translationLanguageHypotheses(_ text: String, maximumCount: Int) -> [NLLanguage: Double] {
    // Language detection is called by concurrent bubble layouts and thread
    // history loading. Never share NaturalLanguage's mutable model across calls.
    let recognizer = NLLanguageRecognizer()
    recognizer.processString(text)
    return recognizer.languageHypotheses(withMaximum: maximumCount)
}
