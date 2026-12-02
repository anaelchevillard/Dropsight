import Foundation

/// The app's own texts (menus, messages) in the interface language, from the same translation files as the page
/// (Web/i18n-xx.json: French text → translation). French is the source language.
enum L10n {
    static let codes = ["fr", "en", "es", "de", "it"]
    nonisolated(unsafe) private static var cache: (lang: String, dict: [String: String]) = ("fr", [:])

    /// "" in the settings = the system's language; English when it is none of the five.
    static var lang: String {
        let chosen = UserDefaults.standard.string(forKey: "language") ?? ""
        let code = chosen.isEmpty ? String((Locale.preferredLanguages.first ?? "en").prefix(2)) : chosen
        return codes.contains(code) ? code : "en"
    }

    static func dict() -> [String: String] {
        let l = lang
        if cache.lang != l {
            let url = ShowController.webDir.appendingPathComponent("i18n-\(l).json")
            let d = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
            cache = (l, l == "fr" ? [:] : d)
        }
        return cache.dict
    }
}

/// `tr("Analyse %@ %", 42)`: the French text translated, each %@ replaced in turn.
func tr(_ s: String, _ args: Any...) -> String {
    var r = L10n.dict()[s] ?? s
    for a in args {
        guard let range = r.range(of: "%@") else { break }
        r.replaceSubrange(range, with: "\(a)")
    }
    return r
}
