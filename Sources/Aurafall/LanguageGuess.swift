import Foundation

/// The Mandarin speech recognizer's transcript and confidence.
struct Heard: Sendable { var text = "", confidence = 0.0 }

enum LanguageGuess {
    /// The Mandarin model writes English in Latin letters. Those recordings go to the English recognizer.
    static func pick(mandarin: Heard) -> Language {
        if mandarin.confidence >= 0.25, mandarin.text.unicodeScalars.contains(where: { $0.properties.isIdeographic }) { return .zh }
        return .en
    }

    /// At the Mac both recognizers listen, and this says whose words count; nil: the English one's. Apple's makes half as many mistakes in Mandarin, but writes
    /// Mandarin for some English too, so it takes a second sign: the English one wrote Chinese as well, or Apple's is quite sure.
    /// On 200 recordings this took one Mandarin sentence of 100 for English, and no English one for Mandarin.
    static func mandarin(_ heard: Heard, unlike english: String?) -> String? {
        let han = heard.text.unicodeScalars.count { $0.properties.isIdeographic }, words = heard.text.matches(of: #/[A-Za-z'’]+/#).count
        guard han > words, isChinese(english ?? "") || heard.confidence >= 0.75, !Chinese.canBeNoise(heard.text) else { return nil }
        return heard.text
    }
    static func isChinese(_ text: String) -> Bool { text.unicodeScalars.contains(where: \.properties.isIdeographic) }

    /// App names in Latin letters are common in Mandarin requests.
    static func typed(_ text: String, last: Language) -> Language {
        let startsChinese = text.first(where: \.isLetter).map { $0.unicodeScalars.contains { $0.properties.isIdeographic } } ?? false
        return Language.of(text, expecting: startsChinese ? .zh : last)
    }
}
