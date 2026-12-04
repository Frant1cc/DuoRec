import Foundation

nonisolated enum InterfaceLanguage: String, CaseIterable {
    case system
    case english = "en"
    case simplifiedChinese = "zh-Hans"

    private static let preferenceKey = "AppleLanguages"
    private static let supported = allCases.filter { $0 != .system }.map(\.rawValue)
    private static let bundles = Dictionary(uniqueKeysWithValues: supported.compactMap { language -> (String, Bundle)? in
        guard let url = Bundle.main.url(forResource: language, withExtension: "lproj"),
              let bundle = Bundle(url: url) else { return nil }
        return (language, bundle)
    })

    static var selected: Self {
        // Read the app's override without inheriting the system language list.
        guard let bundleID = Bundle.main.bundleIdentifier,
              let languages = UserDefaults.standard.persistentDomain(forName: bundleID)?[preferenceKey] as? [String],
              !languages.isEmpty else { return .system }

        return bestMatch(for: languages)
    }

    var locale: Locale {
        let language = Locale.Language(identifier: resolved.rawValue)
        var components = Locale.Components(locale: .autoupdatingCurrent)
        components.languageComponents.languageCode = language.languageCode
        components.languageComponents.script = language.script
        return Locale(components: components)
    }

    static var bundle: Bundle { bundles[selected.resolved.rawValue] ?? .main }

    static func bundle(for locale: Locale) -> Bundle {
        bundles[bestMatch(for: [locale.identifier]).rawValue] ?? .main
    }

    private var resolved: Self {
        guard self == .system else { return self }
        let global = UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)
        return Self.bestMatch(for: global?[Self.preferenceKey] as? [String] ?? Locale.preferredLanguages)
    }

    private static func bestMatch(for languages: [String]) -> Self {
        let preferred = Bundle.preferredLocalizations(from: supported, forPreferences: languages)
        return preferred.first.flatMap(Self.init(rawValue:)) ?? .english
    }

    func save() {
        if self == .system {
            UserDefaults.standard.removeObject(forKey: Self.preferenceKey)
        } else {
            UserDefaults.standard.set([rawValue], forKey: Self.preferenceKey)
        }
    }
}
