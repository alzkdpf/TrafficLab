import Foundation

enum FlowExporter {
    static func data(_ list: [CapturedFlow], format: String) throws -> Data {
        let data: Data
        if format == "csv" {
            func q(_ s: String) -> String {
                // Spreadsheet formula injection protection; CSV quoting alone is insufficient.
                let guarded = "=+-@\t\r".contains(s.first ?? " ") ? "'" + s : s
                return "\"" + guarded.replacingOccurrences(of: "\"", with: "\"\"") + "\""
            }
            let rows = list.map { f in [f.method, f.url, String(f.status),
                                       String(format: "%.1f", f.durationMs), String(f.size)].map(q).joined(separator: ",") }
            data = ("method,url,status,duration_ms,size\r\n" + rows.joined(separator: "\r\n")).data(using: .utf8)!
        } else if format == "har" {
            let iso = ISO8601DateFormatter()
            func hs(_ values: [[String]]) -> [[String: String]] {
                values.filter { $0.count == 2 }.map { ["name": $0[0], "value": $0[1]] }
            }
            func header(_ name: String, _ values: [[String]]) -> String? {
                values.first { $0.count == 2 && $0[0].caseInsensitiveCompare(name) == .orderedSame }?[1]
            }
            let entries: [[String: Any]] = list.map { f in
                ["startedDateTime": iso.string(from: Date(timeIntervalSince1970: f.timestamp)),
                 "time": f.durationMs,
                 "request": ["method": f.method, "url": f.url, "httpVersion": f.httpVersion,
                             "cookies": [], "headers": hs(f.requestHeaders),
                             "queryString": (URLComponents(string: f.url)?.queryItems ?? []).map { ["name": $0.name, "value": $0.value ?? ""] },
                             "headersSize": -1, "bodySize": -1,
                             "postData": ["mimeType": header("content-type", f.requestHeaders) ?? "application/octet-stream", "text": f.requestBody]],
                 "response": ["status": f.status, "statusText": "", "httpVersion": f.httpVersion,
                              "cookies": [], "headers": hs(f.responseHeaders), "redirectURL": header("location", f.responseHeaders) ?? "",
                              "headersSize": -1, "bodySize": f.size,
                              "content": ["size": f.size, "mimeType": header("content-type", f.responseHeaders) ?? "application/octet-stream", "text": f.responseBody]],
                 "cache": [:], "timings": ["send": 0, "wait": f.durationMs, "receive": 0],
                 "_trafficlab": ["requestBodyTruncated": f.requestBodyTruncated,
                                 "responseBodyTruncated": f.responseBodyTruncated,
                                 "requestBodyUnavailable": f.requestBodyUnavailable,
                                 "responseBodyUnavailable": f.responseBodyUnavailable,
                                 "bodySizesApproximate": true,
                                 "timingsApproximate": true, "error": f.error]]
            }
            data = try JSONSerialization.data(withJSONObject: ["log": ["version": "1.2",
                "creator": ["name": "TrafficLab", "version": "0.1"], "entries": entries]], options: [.prettyPrinted, .sortedKeys])
        } else {
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            data = try encoder.encode(list)
        }
        return data
    }

}
