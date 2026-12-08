import Foundation

struct CacheEvidence {
    let provider: String
    let status: String
    let header: String
    let value: String

    static func read(_ headers: [[String]]) -> [Self] {
        var results: [Self] = []
        for field in headers where field.count == 2 {
            let name = field[0]
            let value = field[1].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { continue }
            switch name.lowercased() {
            case "cf-cache-status":
                results.append(Self(provider: "Cloudflare", status: value.uppercased(), header: name, value: value))
            case "x-cache", "x-cache-remote":
                let normalized = value.lowercased()
                let token = value.split(whereSeparator: \.isWhitespace).first.map { String($0).uppercased() } ?? ""
                let provider: String
                let status: String
                if normalized.contains(" from cloudfront") {
                    provider = "CloudFront"
                    status = token
                } else if token.hasPrefix("TCP_") {
                    provider = "Akamai"
                    status = String(token.dropFirst(4))
                } else {
                    provider = "CDN"
                    status = value
                }
                results.append(Self(provider: provider, status: status, header: name, value: value))
            case "server-timing":
                for metric in value.split(separator: ",") {
                    let token = metric.split(separator: ";").first?.trimmingCharacters(in: .whitespaces).lowercased()
                    let states = ["cdn-cache-hit": "HIT", "cdn-cache-miss": "MISS", "cdn-cache-refresh": "REFRESH"]
                    if let token, let status = states[token],
                       headers.contains(where: { $0.count == 2 && $0[0].lowercased() == "x-amz-cf-id" }) {
                        results.append(Self(provider: "CloudFront", status: status, header: name, value: String(metric)))
                    }
                }
            case "cache-status", "x-cache-status":
                results.append(Self(provider: "CDN", status: value, header: name, value: value))
            default:
                break
            }
        }
        return results
    }
}

extension CapturedFlow {
    var cacheEvidence: [CacheEvidence] { CacheEvidence.read(responseHeaders) }

    var cacheSummary: String {
        if let storedCache { return storedCache }
        var seen = Set<String>()
        return cacheEvidence.map { $0.provider + " " + $0.status }
            .filter { seen.insert($0).inserted }.joined(separator: " · ")
    }

    var cacheAge: String? {
        responseHeaders.first { $0.count == 2 && $0[0].lowercased() == "age" }?[1]
    }
}
