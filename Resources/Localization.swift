import Foundation

public enum AppStrings {
    private static let resources: Bundle = {
        if Bundle.main.bundleURL.pathExtension == "app" { return .main }
        return .module
    }()
    private static let english = catalog("en")
    private static let korean = catalog("ko")

    public static func text(_ key: String, _ arguments: CVarArg...) -> String {
        let fallback = english?.localizedString(forKey: key, value: nil, table: nil) ?? key
        let value = resources.localizedString(forKey: key, value: fallback, table: nil)
        guard !arguments.isEmpty else { return value }
        return String(format: value, locale: .current, arguments: arguments)
    }

    public static func searchText(_ key: String) -> String {
        [english, korean].compactMap { bundle in
            bundle?.localizedString(forKey: key, value: nil, table: nil)
        }.joined(separator: " ")
    }

    private static func catalog(_ language: String) -> Bundle? {
        guard let url = resources.resourceURL?.appendingPathComponent("\(language).lproj") else { return nil }
        return Bundle(url: url)
    }
}
