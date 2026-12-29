import Foundation

/// A language the app can both recognize (TinyASR) and translate (iOS Translation framework).
struct Lang: Identifiable, Hashable {
    let code: String    // language code, the same for TinyASR and as the base of the others
    let name: String
    let pack: String    // TinyASR pack file name without ".tzf"
    let apple: String   // preferred identifier for the Translation framework
    let voice: String   // preferred voice language for speech

    var id: String { code }

    /// TinyASR has 75 languages; these are the ones iOS can also translate offline.
    static let all: [Lang] = [
        Lang(code: "en", name: "Английский", pack: "en-ru-uk", apple: "en-US", voice: "en-US"),
        Lang(code: "ar", name: "Арабский", pack: "ar", apple: "ar", voice: "ar-001"),
        Lang(code: "vi", name: "Вьетнамский", pack: "vi", apple: "vi", voice: "vi-VN"),
        Lang(code: "id", name: "Индонезийский", pack: "id-ms", apple: "id", voice: "id-ID"),
        Lang(code: "es", name: "Испанский", pack: "en-es-it-pt", apple: "es-ES", voice: "es-ES"),
        Lang(code: "it", name: "Итальянский", pack: "en-es-it-pt", apple: "it", voice: "it-IT"),
        Lang(code: "zh", name: "Китайский", pack: "zh", apple: "zh-Hans", voice: "zh-CN"),
        Lang(code: "ko", name: "Корейский", pack: "ko", apple: "ko", voice: "ko-KR"),
        Lang(code: "de", name: "Немецкий", pack: "fr-de", apple: "de", voice: "de-DE"),
        Lang(code: "nl", name: "Нидерландский", pack: "nl-sv-no-da-is-af", apple: "nl", voice: "nl-NL"),
        Lang(code: "pl", name: "Польский", pack: "pl-cs-sk", apple: "pl", voice: "pl-PL"),
        Lang(code: "pt", name: "Португальский", pack: "en-es-it-pt", apple: "pt-BR", voice: "pt-BR"),
        Lang(code: "ru", name: "Русский", pack: "en-ru-uk", apple: "ru", voice: "ru-RU"),
        Lang(code: "th", name: "Тайский", pack: "th-lo", apple: "th", voice: "th-TH"),
        Lang(code: "tr", name: "Турецкий", pack: "tr-az", apple: "tr", voice: "tr-TR"),
        Lang(code: "uk", name: "Украинский", pack: "en-ru-uk", apple: "uk", voice: "uk-UA"),
        Lang(code: "fr", name: "Французский", pack: "fr-de", apple: "fr", voice: "fr-FR"),
        Lang(code: "hi", name: "Хинди", pack: "hi-mr-ur", apple: "hi", voice: "hi-IN"),
        Lang(code: "ja", name: "Японский", pack: "ja", apple: "ja", voice: "ja-JP"),
    ]

    static func byCode(_ code: String?) -> Lang? {
        all.first { $0.code == code }
    }

    /// The Translation framework names languages with regions and scripts ("en-US", "zh-Hans"):
    /// the system's own value for this language, or nil when iOS cannot translate it.
    func translationLanguage(in supported: [Locale.Language]) -> Locale.Language? {
        let candidates = supported.filter { $0.languageCode?.identifier == code }
        let preferred = Locale.Language(identifier: apple)
        return candidates.first { $0.maximalIdentifier == preferred.maximalIdentifier } ?? candidates.first
    }
}
