import Foundation

struct HostsProfile: Codable, Identifiable {
    var id = UUID()
    var name: String
    var contents: String
    var testHost: String?

    var routes: [String: HostsRoute] {
        var result: [String: HostsRoute] = [:]
        for line in contents.split(whereSeparator: \.isNewline) {
            let fields = line.prefix { $0 != "#" }.split(whereSeparator: \.isWhitespace)
            guard let address = fields.first, let target = HostsRoute(address: String(address)) else { continue }
            for field in fields.dropFirst() {
                let host = SystemHosts.normalize(field)
                guard host.contains("."), !host.hasSuffix(".local"), !host.contains("*"),
                      AppModel.parseCaptureDomains(host) == [host],
                      host != "trafficlab-probe.invalid" else { continue }
                result[host] = target
            }
        }
        return result
    }

    var testURL: URL? {
        let routes = routes
        let host = testHost.flatMap { routes[$0] == nil ? nil : $0 } ?? routes.keys.sorted().first
        return host.flatMap { URL(string: "https://" + $0) }
    }
}

struct HostsRoute: Codable, Equatable {
    let host: String
    let port: Int

    init?(address: String) {
        let value = address == "::1" ? "[::1]" : address
        guard let url = URLComponents(string: "http://" + value),
              let host = url.host?.trimmingCharacters(in: CharacterSet(charactersIn: "[]")),
              ["127.0.0.1", "::1"].contains(host),
              url.user == nil, url.password == nil, url.path.isEmpty, url.query == nil, url.fragment == nil,
              (1...65535).contains(url.port ?? 80) else { return nil }
        self.host = host
        port = url.port ?? 80
    }
}
