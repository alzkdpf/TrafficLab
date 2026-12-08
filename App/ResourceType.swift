import Foundation

extension CapturedFlow {
    var resourceType: String {
        if let storedType { return storedType }
        if method == "TLS" { return "TLS" }
        if status == 0 { return L10n.text("Connection Failed") }
        let mime = responseHeaders.first {
            $0.count == 2 && $0[0].caseInsensitiveCompare("Content-Type") == .orderedSame
        }?[1].split(separator: ";", maxSplits: 1).first?
            .trimmingCharacters(in: .whitespaces).lowercased()

        switch mime {
        case "image/jpeg", "image/jpg": return "JPG"
        case "image/svg+xml": return "SVG"
        case "image/x-icon", "image/vnd.microsoft.icon": return "ICO"
        case "text/html", "application/xhtml+xml": return "HTML"
        case "text/css": return "CSS"
        case "text/javascript", "application/javascript", "application/x-javascript": return "JS"
        case "application/json": return "JSON"
        case "text/xml", "application/xml": return "XML"
        case "application/pdf": return "PDF"
        case "text/plain": return L10n.text("Text")
        case "text/csv": return "CSV"
        case "text/event-stream": return "SSE"
        case "application/wasm": return "WASM"
        case "application/zip": return "ZIP"
        case "application/vnd.apple.mpegurl", "application/x-mpegurl": return "HLS"
        case nil, "application/octet-stream", "binary/octet-stream":
            let ext = URL(string: url)?.pathExtension.lowercased() ?? ""
            switch ext {
            case "jpg", "jpeg": return "JPG"
            case "mjs", "cjs", "js": return "JS"
            case "webp", "png", "gif", "avif", "svg", "ico", "bmp", "heic", "css", "html",
                 "json", "xml", "pdf", "woff", "woff2", "ttf", "mp4", "webm", "mp3", "txt":
                return ext.uppercased()
            default:
                if status == 204 || status == 205 || status == 304 || method == "HEAD" { return L10n.text("No Body") }
                if mime != nil || responseBody.hasPrefix("[Binary content:") { return L10n.text("Binary") }
                if !responseBody.isEmpty { return L10n.text("Text") }
                return L10n.text("Unspecified")
            }
        case let value?:
            if value.hasSuffix("+json") { return "JSON" }
            if value.hasSuffix("+xml") { return "XML" }
            if value.hasPrefix("image/") || value.hasPrefix("font/") {
                return String(value.split(separator: "/").last ?? "").uppercased()
            }
            if value.hasPrefix("video/") { return L10n.text("Video") }
            if value.hasPrefix("audio/") { return L10n.text("Audio") }
            if value.hasPrefix("text/") { return L10n.text("Text · ") + String(value.dropFirst(5)) }
            return value
        }
    }
}
