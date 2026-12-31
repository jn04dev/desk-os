import DeskCore
import Foundation
import Network

/// A responsive page and its style sheet, served from this machine the way desk-server serves an HTML preview:
/// under `/api/files/view/<token>/`, with a sandbox policy. It also answers `POST /api/files/resolve` for a
/// `DeskStore`, so the whole preview pane can run on it (JND-219).
final class PreviewPageServer: HTTPTransport, @unchecked Sendable {
    static let folder = "/Users/demo/scratch/site"
    private static let prefix = "/api/files/view/token-1/"

    private let listener: NWListener
    private let queue = DispatchQueue(label: "PreviewPageServer")
    private let lock = NSLock()
    private var asked: [String] = []

    private init(_ listener: NWListener) { self.listener = listener }

    static func start() async throws -> PreviewPageServer {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let server = PreviewPageServer(try NWListener(using: parameters))
        server.listener.newConnectionHandler = { [weak server] in server?.serve($0) }
        let states = AsyncStream<NWListener.State> { continuation in
            server.listener.stateUpdateHandler = { continuation.yield($0) }
        }
        server.listener.start(queue: server.queue)
        for await state in states {
            if case .ready = state { break }
            if case .failed(let error) = state { throw error }
        }
        return server
    }

    func stop() { listener.cancel() }

    var origin: URL { URL(string: "http://127.0.0.1:\(listener.port!.rawValue)")! }
    var pathPrefix: String { Self.prefix }
    func pageURL(_ name: String = "index.html") -> URL { URL(string: "\(origin)\(Self.prefix)\(name)")! }

    /// How often a page or asset was fetched.
    func count(_ name: String) -> Int { lock.withLock { asked.filter { $0 == Self.prefix + name }.count } }

    // MARK: - The server of the web view

    private func serve(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, _, _ in
            let words = String(decoding: data ?? Data(), as: UTF8.self).split(separator: " ", maxSplits: 2)
            guard let self, words.count > 1 else { return connection.cancel() }
            let path = String(words[1])
            self.lock.withLock { self.asked.append(path) }
            let (type, body): (String, String) = switch path {
            case Self.prefix + "index.html": ("text/html", Self.page)
            case Self.prefix + "style.css": ("text/css", Self.style)
            case Self.prefix + "other.html": ("text/html", "<!doctype html><title>Other</title><p id=other>Other page")
            default: ("text/plain", "")
            }
            let head = [
                "HTTP/1.1 \(body.isEmpty ? "404 Not Found" : "200 OK")", "Content-Type: \(type); charset=utf-8",
                "Content-Length: \(body.utf8.count)", "Cache-Control: no-store", "Connection: close",
                "Content-Security-Policy: sandbox allow-scripts; default-src 'self' 'unsafe-inline'; connect-src 'none'",
            ].joined(separator: "\r\n")
            connection.send(content: Data("\(head)\r\n\r\n\(body)".utf8), completion: .contentProcessed { _ in connection.cancel() })
        }
    }

    // MARK: - The server of the store

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        var answer: [String: Any] = ["ok": true]
        if request.url?.path == "/api/files/resolve", let body = request.httpBody,
           let path = (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["path"] as? String {
            let name = (path as NSString).lastPathComponent
            answer = name.hasSuffix(".md")
                ? ["ok": true, "kind": "markdown", "title": name, "path": path, "content": "# Notes\n\nSome text."]
                : ["ok": true, "kind": "html", "title": name, "path": path, "viewUrl": "\(Self.prefix)\(name)"]
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
        return (try JSONSerialization.data(withJSONObject: answer), response)
    }

    // MARK: - The page

    static let page = """
    <!doctype html><html lang="en"><head><meta charset="utf-8"><title>Harbour House</title>
    <meta name="viewport" content="width=device-width, initial-scale=1"><link rel="stylesheet" href="style.css"></head>
    <body><header><strong>Harbour House</strong><nav><a id="external" href="https://example.com/">Visit</a>
    <a id="sibling" href="other.html">Rooms</a></nav><span id="menu">Menu</span></header>
    <section class="hero"><h1>A quiet place by the water</h1><p>This layout is <b class="which"></b> and the page is <b id="size"></b>.</p>
    <button id="book">Book a stay</button></section>
    <main>\((1...9).map { "<article><h2>Room \($0)</h2><p>Sea view, breakfast and late checkout.</p></article>" }.joined())</main>
    <script>
      window.clicks = []; window.wheels = [];
      addEventListener('wheel', e => wheels.push(e.target.id), { passive: true });
      addEventListener('click', e => clicks.push([e.target.id, Math.round(e.clientX), Math.round(e.clientY)]));
      const size = () => document.getElementById('size').textContent = innerWidth + ' x ' + innerHeight;
      addEventListener('resize', size); size();
    </script></body></html>
    """

    static let style = """
    :root { color-scheme: light dark; --ink: #1d2a30; --paper: #fbfaf6; --card: #ffffff; --line: #d9d6cc; --sea: #1f5f6b; }
    @media (prefers-color-scheme: dark) { :root { --ink: #ece9e1; --paper: #14191b; --card: #1e2528; --line: #333d41; --sea: #7fc3cf; } }
    * { box-sizing: border-box; margin: 0; }
    body { font: 16px/1.5 -apple-system, sans-serif; color: var(--ink); background: var(--paper); }
    header { display: flex; align-items: center; justify-content: space-between; padding: 16px 20px; border-bottom: 1px solid var(--line); }
    nav { display: none; gap: 24px; } a { color: var(--sea); }
    .hero { min-height: 50vh; padding: 32px 20px; display: flex; flex-direction: column; justify-content: center; gap: 16px; align-items: flex-start; }
    h1 { font-size: 34px; line-height: 1.15; } h2 { font-size: 19px; }
    button { font: inherit; padding: 12px 20px; border: 0; border-radius: 8px; color: var(--paper); background: var(--sea); }
    main { display: grid; gap: 16px; padding: 20px; grid-template-columns: 1fr; }
    article { background: var(--card); border: 1px solid var(--line); border-radius: 10px; padding: 20px; min-height: 140px; }
    .which::after { content: "phone"; }
    @media (min-width: 420px) { .which::after { content: "large phone"; } h1 { font-size: 40px; } }
    @media (min-width: 700px) { .which::after { content: "tablet"; } nav { display: flex; } #menu { display: none; }
      main { grid-template-columns: repeat(2, 1fr); } h1 { font-size: 52px; } }
    @media (min-width: 1200px) { .which::after { content: "desktop"; } main { grid-template-columns: repeat(3, 1fr); padding: 40px 80px; }
      header { padding: 20px 80px; } .hero { padding: 40px 80px; } h1 { font-size: 72px; } }
    """
}
