import Foundation

/// A felület nyelve. Alapértelmezés: a rendszeré (magyar rendszeren magyar, minden máson angol).
enum Language: String, CaseIterable {
    case system, hu, en

    private static let key = "language"

    /// A beállításokban választott érték.
    static var selected: Language {
        get { UserDefaults.standard.string(forKey: key).flatMap(Language.init) ?? .system }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
    }

    /// A ténylegesen használt nyelv (`hu` vagy `en`).
    static var current: Language {
        selected == .system ? resolve(Locale.preferredLanguages) : selected
    }

    /// Az első támogatott nyelv a rendszer nyelvlistájáról; ha egyik sem az, angol.
    static func resolve(_ preferred: [String]) -> Language {
        for id in preferred {
            switch Locale(identifier: id).language.languageCode?.identifier {
            case "hu": return .hu
            case "en": return .en
            default: continue
            }
        }
        return .en
    }

    /// Ahogy a választólistában megjelenik: a nyelvek a saját nevükön.
    var title: String {
        switch self {
        case .system: L("Rendszer nyelve", "System language")
        case .hu: "Magyar"
        case .en: "English"
        }
    }
}

/// A felület egy szövege az aktuális nyelven.
func L(_ hu: String, _ en: String) -> String { Language.current == .hu ? hu : en }
