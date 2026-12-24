import Foundation
import WebKit

/// Links inside rendered pages that the app handles itself:
/// `oj-action://open|edit|quicklook?path=…` for an entry or
/// photo, and `oj-action://tag?name=…` to show a tag.
nonisolated enum EntryLink {
    static let scheme = "oj-action"
    enum Action: String { case open, edit, quicklook }

    /// The entry file named by an `oj-action://…?path=` link.
    static func file(fromActionLink href: String) -> URL? {
        guard let c = URLComponents(string: href), c.scheme == scheme,
              let path = c.queryItems?.first(where: { $0.name == "path" })?.value else { return nil }
        return URL(fileURLWithPath: path)
    }

    /// `oj-action://tag?name=…`: show the feed filtered to that tag.
    static func tagLink(_ tag: String) -> String {
        var c = URLComponents()
        c.scheme = scheme
        c.host = "tag"
        c.queryItems = [URLQueryItem(name: "name", value: tag)]
        return c.string ?? "#"
    }

    static func actionLink(_ action: Action, for url: URL) -> String {
        var c = URLComponents()
        c.scheme = scheme
        c.host = action.rawValue
        c.queryItems = [URLQueryItem(name: "path", value: url.path)]
        return c.string ?? "#"
    }
}

/// Serves photos under the journal root to the web view as
/// `ojfile://display/<relative path>`: a smaller cached copy of a photo, or a
/// still frame of a video (see `MediaCache`). Anything outside the root is
/// refused. All file work happens off the main thread so the window never stalls.
final class LocalFileSchemeHandler: NSObject, WKURLSchemeHandler {
    nonisolated static let scheme = "ojfile"
    var root: URL?
    /// Requests still in flight, each with its own token (task addresses can be
    /// reused); WebKit throws if a stopped task is answered.
    private var active: [ObjectIdentifier: UUID] = [:]

    nonisolated static func url(for file: URL, root: URL) -> URL? {
        let rootPath = root.standardizedFileURL.path
        let path = file.standardizedFileURL.path
        guard path.hasPrefix(rootPath + "/") else { return nil }
        let rel = String(path.dropFirst(rootPath.count + 1))
        guard let encoded = rel.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { return nil }
        return URL(string: "\(scheme)://display/\(encoded)")
    }

    /// The inverse of `url(for:root:)`: the original file an `ojfile://` URL refers
    /// to, or nil if it isn't one or points outside the journal.
    nonisolated static func file(for url: URL, root: URL) -> URL? {
        guard url.scheme == scheme else { return nil }
        let rel = url.path.removingPercentEncoding ?? url.path
        // From the standardized root: a photo that isn't downloaded doesn't exist
        // here, and wouldn't standardize the same way (e.g. /private/var).
        let base = root.standardizedFileURL
        let file = base.appending(path: rel).standardizedFileURL
        return file.path.hasPrefix(base.path + "/") ? file : nil
    }

    private struct Reply: Sendable {
        var status: Int
        var headers: [String: String]
        var data: Data
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let root, let reqURL = task.request.url, let file = Self.file(for: reqURL, root: root) else {
            task.didFailWithError(URLError(.fileDoesNotExist)); return
        }
        let id = ObjectIdentifier(task)
        let token = UUID()
        active[id] = token
        nonisolated(unsafe) let task = task
        Task.detached(priority: .userInitiated) { [weak self] in
            let result: Result<Reply, Error>
            do {
                result = .success(try await Self.displayReply(file))
            } catch {
                result = .failure(error)
            }
            // It may have been laid out before its size was known: set the real one just before it shows.
            if let size = MediaCache.displaySize(of: file) {
                await Self.resize(reqURL, to: size, in: webView)
            }
            await self?.deliver(result, to: task, id: id, token: token, url: reqURL)
        }
    }

    /// Gives a photo or video on the page its real size. (Page scripts are off, but
    /// the app can still run its own.)
    private static func resize(_ url: URL, to size: CGSize, in webView: WKWebView) {
        guard let src = try? String(decoding: JSONEncoder().encode(url.absoluteString), as: UTF8.self) else { return }
        let box = MarkdownRenderer.mediaBox(size)
        webView.evaluateJavaScript("""
            for (const i of document.images) if (i.src === \(src)) {
              i.width = \(box.width); i.height = \(box.height);
              i.closest('a.media')?.classList.toggle('shrunk', \(box.shrunk));
            }
            """, completionHandler: nil)
    }

    /// Answers a request on the main thread, unless WebKit stopped it meanwhile.
    private func deliver(_ result: Result<Reply, Error>, to task: any WKURLSchemeTask,
                         id: ObjectIdentifier, token: UUID, url: URL) {
        guard active[id] == token else { return }
        active[id] = nil
        switch result {
        case .success(let reply):
            guard let response = HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: "HTTP/1.1",
                                                 headerFields: reply.headers) else {
                task.didFailWithError(URLError(.cannotParseResponse)); return
            }
            task.didReceive(response)
            task.didReceive(reply.data)
            task.didFinish()
        case .failure(let error):
            task.didFailWithError(error)
        }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
        active[ObjectIdentifier(task)] = nil
    }

    nonisolated private static func displayReply(_ file: URL) async throws -> Reply {
        do {
            let (data, mime) = try await MediaCache.displayData(for: file)
            return Reply(status: 200, headers: ["Content-Type": mime, "Content-Length": String(data.count)], data: data)
        } catch is MediaCache.NotDownloaded {
            // An empty image, so the page shows its grey box rather than a broken
            // one; asked for again next time the page loads.
            return Reply(status: 200, headers: ["Content-Type": "image/svg+xml", "Content-Length": String(emptyImage.count),
                                                "Cache-Control": "no-store"], data: emptyImage)
        }
    }

    /// A transparent 1×1 image.
    nonisolated private static let emptyImage = Data(#"<svg xmlns="http://www.w3.org/2000/svg" width="1" height="1"/>"#.utf8)
}

