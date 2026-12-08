import Foundation

enum HTMLBodyPreview {
    static func document(_ html: String) -> String {
        let policy = """
        <!doctype html>
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data:; base-uri 'none'; form-action 'none'">
        <meta name="referrer" content="no-referrer">
        """
        let escaped = (policy + html)
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")

        return """
        <!doctype html>
        <meta charset="utf-8">
        <title>\(L10n.text("TrafficLab · HTML Preview"))</title>
        <style>
        html, body { margin: 0; height: 100%; }
        iframe { display: block; border: 0; width: 100%; height: 100%; }
        </style>
        <iframe title="\(L10n.text("Captured HTML"))" sandbox referrerpolicy="no-referrer" srcdoc="\(escaped)"></iframe>
        """
    }

    static func write(_ html: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("TrafficLab-HTML-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]
        )
        let url = directory.appendingPathComponent("preview.html")
        do {
            try document(html).write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }
}
