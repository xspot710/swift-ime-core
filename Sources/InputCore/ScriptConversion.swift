import Foundation

/// 繁簡轉換 at output time only: the engine, lexicon and learning stay Traditional.
/// Uses the system's ICU transform (character by character, no data to ship), so a few
/// one-to-many characters follow the common reading (乾燥 → 干燥, but also 乾隆 → 干隆).
public enum ScriptConversion {
    private static let toSimplified = StringTransform("Hant-Hans")
    public static func simplified(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: { $0.value >= 0x2E80 }) else { return text }
        return text.applyingTransform(toSimplified, reverse: false) ?? text
    }
}
