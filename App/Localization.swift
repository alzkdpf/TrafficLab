import Foundation

enum TrafficLabResources {
    static let bundle: Bundle = {
        if let resources = Bundle.main.resourceURL,
           let packaged = Bundle(url: resources.appendingPathComponent("TrafficLab_TrafficLab.bundle")) {
            return packaged
        }
        #if TRAFFICLAB_PACKAGED
        return .main
        #else
        return .module
        #endif
    }()
}

enum L10n {
    private static let placeholder = try! NSRegularExpression(pattern: #"\{([0-9]+)\}"#)

    static func text(_ key: String, _ arguments: Any..., bundle: Bundle = TrafficLabResources.bundle) -> String {
        let template = bundle.localizedString(forKey: key, value: key, table: nil)
        guard !arguments.isEmpty else { return template }
        let result = NSMutableString(string: template)
        let range = NSRange(location: 0, length: result.length)
        for match in placeholder.matches(in: template, range: range).reversed() {
            guard let index = Int(result.substring(with: match.range(at: 1))), arguments.indices.contains(index) else { continue }
            result.replaceCharacters(in: match.range, with: String(describing: arguments[index]))
        }
        return result as String
    }
}
