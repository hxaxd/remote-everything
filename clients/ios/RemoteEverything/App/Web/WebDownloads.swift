import UIKit
import UniformTypeIdentifiers
import WebKit

final class WebDownloads: NSObject, WKDownloadDelegate {
    static let blobMessageName = "RemoteEverythingBlob"
    var handler: GatewayChallengeHandler
    private let onNotice: (String) -> Void
    private var savedDownloads: [ObjectIdentifier: URL] = [:]
    private var blobSinks: [String: BlobSink] = [:]

    private struct BlobSink {
        var mime: String
        var data: Data
    }

    init(handler: GatewayChallengeHandler, onNotice: @escaping (String) -> Void) {
        self.handler = handler
        self.onNotice = onNotice
    }

    lazy var blobRelay = ScriptMessageRelay { [weak self] message in
        guard let body = message.body as? [String: Any] else { return }
        self?.receive(blobMessage: body)
    }

    func download(
        _ download: WKDownload,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        handler.respond(to: challenge, completionHandler: completionHandler)
    }

    func download(
        _ download: WKDownload,
        decideDestinationUsing response: URLResponse,
        suggestedFilename: String,
        completionHandler: @escaping (URL?) -> Void
    ) {
        let destination = Self.downloadsDirectory()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
            .appendingPathComponent(sanitised(suggestedFilename))
        try? FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        savedDownloads[ObjectIdentifier(download)] = destination
        completionHandler(destination)
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let file = savedDownloads.removeValue(forKey: ObjectIdentifier(download)) else { return }
        onNotice(l10n(MessageKeys.WEB_DOWNLOAD_SAVED, file.lastPathComponent))
        Self.share(file)
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        savedDownloads.removeValue(forKey: ObjectIdentifier(download))
        onNotice(l10n(MessageKeys.WEB_DOWNLOAD_FAILED))
    }

    func fetchBlob(_ url: URL, in webView: WKWebView) {
        let token = UUID().uuidString
        blobSinks[token] = BlobSink(mime: "application/octet-stream", data: Data())
        let script = """
        (async () => {
          const post = (message) => window.webkit.messageHandlers.\(Self.blobMessageName).postMessage(message);
          const b64 = (bytes) => {
            let text = '';
            for (let i = 0; i < bytes.length; i += 32768) {
              text += String.fromCharCode.apply(null, bytes.subarray(i, i + 32768));
            }
            return btoa(text);
          };
          try {
            const response = await fetch(\(Self.javascriptString(url.absoluteString)));
            const blob = await response.blob();
            post({ token: \(Self.javascriptString(token)), kind: 'begin', data: blob.type || '' });
            const reader = blob.stream().getReader();
            while (true) {
              const { done, value } = await reader.read();
              if (done) break;
              post({ token: \(Self.javascriptString(token)), kind: 'append', data: b64(value) });
            }
            post({ token: \(Self.javascriptString(token)), kind: 'end' });
          } catch (error) {
            post({ token: \(Self.javascriptString(token)), kind: 'fail' });
          }
        })();
        """
        webView.evaluateJavaScript(script)
    }

    private func receive(blobMessage: [String: Any]) {
        guard let token = blobMessage["token"] as? String,
              let kind = blobMessage["kind"] as? String,
              var sink = blobSinks[token] else { return }
        switch kind {
        case "begin":
            sink.mime = (blobMessage["data"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? sink.mime
            blobSinks[token] = sink
        case "append":
            if let chunk = blobMessage["data"] as? String, let bytes = Data(base64Encoded: chunk) {
                sink.data.append(bytes)
                blobSinks[token] = sink
            }
        case "end":
            blobSinks.removeValue(forKey: token)
            finish(blob: sink)
        default:
            blobSinks.removeValue(forKey: token)
            onNotice(l10n(MessageKeys.WEB_DOWNLOAD_FAILED))
        }
    }

    private func finish(blob sink: BlobSink) {
        guard !sink.data.isEmpty else {
            onNotice(l10n(MessageKeys.WEB_DOWNLOAD_FAILED))
            return
        }
        let extensionName = UTType(mimeType: sink.mime)?.preferredFilenameExtension
        let name = extensionName.map { "download.\($0)" } ?? "download"
        let file = Self.downloadsDirectory()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
            .appendingPathComponent(name)
        do {
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try sink.data.write(to: file)
        } catch {
            onNotice(l10n(MessageKeys.WEB_DOWNLOAD_FAILED))
            return
        }
        onNotice(l10n(MessageKeys.WEB_DOWNLOAD_SAVED, file.lastPathComponent))
        Self.share(file)
    }

    func saveDataURL(_ url: URL) {
        let text = url.absoluteString
        guard let comma = text.firstIndex(of: ","), text[..<comma].hasSuffix(";base64") else {
            onNotice(l10n(MessageKeys.WEB_DOWNLOAD_FAILED))
            return
        }
        let header = text[text.index(text.startIndex, offsetBy: 5)..<comma]
        let mime = header.replacingOccurrences(of: ";base64", with: "")
        let payload = String(text[text.index(after: comma)...])
        guard let bytes = Data(base64Encoded: payload) else {
            onNotice(l10n(MessageKeys.WEB_DOWNLOAD_FAILED))
            return
        }
        finish(blob: BlobSink(mime: mime.isEmpty ? "application/octet-stream" : mime, data: bytes))
    }

    private func sanitised(_ name: String) -> String {
        let cleaned = name
            .components(separatedBy: CharacterSet(charactersIn: "\\/:*?\"<>|"))
            .joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "download" : String(cleaned.suffix(120))
    }

    // Documents/Downloads is visible in Files through UIFileSharingEnabled.
    private static func downloadsDirectory() -> URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Downloads", isDirectory: true)
    }

    private static func share(_ file: URL) {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first,
            var controller = scene.keyWindow?.rootViewController else { return }
        while let presented = controller.presentedViewController { controller = presented }
        let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = controller.view
        controller.present(sheet, animated: true)
    }

    private static func javascriptString(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
        return "\"\(escaped)\""
    }
}
