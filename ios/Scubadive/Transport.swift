import Foundation
import CryptoKit

@MainActor protocol Transport: AnyObject {
    var skydiveAvailable: Bool { get }
    var inputAvailable: Bool { get }
    var voiceTools: Bool { get }
    func request(_ path: String, headers: [String: String], body: Data?) async throws -> (Int, Data)
    func close()
}

struct Invitation {
    let origin: String?
    let secret: String

    static func hex(_ value: String, count: Int) -> Bool {
        value.utf8.count == count && value.utf8.allSatisfy {
            (48...57).contains($0) || (97...102).contains($0)
        }
    }

    init?(_ text: String) {
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let manual = input.lowercased().filter { !$0.isWhitespace && $0 != "-" }
        if Self.hex(manual, count: 20) {
            secret = SHA256.hash(data: Data(manual.utf8)).map { String(format: "%02x", $0) }.joined()
            origin = nil
            return
        }
        guard var url = URLComponents(string: input), url.scheme == "https",
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil, url.query == nil,
              let token = url.fragment, Self.hex(token, count: 64) else { return nil }
        secret = token
        if host == "scubadive.dev" {
            guard url.path == "/pair", url.port == nil else { return nil }
            origin = nil
        } else {
            guard url.path.isEmpty || url.path == "/" else { return nil }
            url.fragment = nil
            url.path = ""
            guard let base = url.string else { return nil }
            origin = base
        }
    }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

@MainActor final class DirectLink: Transport {
    private let origin: String
    private let session: URLSession
    private(set) var screenAvailable: Bool?
    private(set) var skydiveAvailable = false
    private(set) var inputAvailable = false
    private(set) var voiceTools = false

    init(origin: String) {
        self.origin = origin
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 90
        session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }

    func request(_ path: String, headers: [String: String], body: Data?) async throws -> (Int, Data) {
        guard let url = URL(string: origin + path) else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.allHTTPHeaderFields = headers
        request.setValue(origin, forHTTPHeaderField: "Origin")
        request.httpBody = body
        switch path {
        case "/pair": request.timeoutInterval = 75
        case "/ping": request.timeoutInterval = 3
        case "/disconnect", "/end": request.timeoutInterval = 2
        default: request.timeoutInterval = 10
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.url == url,
              data.count <= (path == "/frame" ? 2_097_152 : 4096) else {
            throw URLError(.badServerResponse)
        }
        if path == "/ping", http.statusCode == 204 {
            inputAvailable = http.value(forHTTPHeaderField: "x-scubadive-input") == "on"
            voiceTools = http.value(forHTTPHeaderField: "x-scubadive-voice-tools") == "on"
            skydiveAvailable = http.value(forHTTPHeaderField: "x-scubadive-skydive") == "on"
            if let value = http.value(forHTTPHeaderField: "x-scubadive-screen") {
                screenAvailable = value == "on"
            }
        }
        return (http.statusCode, data)
    }

    func close() { session.invalidateAndCancel() }
}
