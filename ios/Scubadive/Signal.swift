import CryptoKit
import Foundation
@preconcurrency import WebRTC

/// One encrypted offer/answer exchange. Only a digest of the invitation is
/// sent in the URL. The two AES keys deliberately have different domains.
@MainActor
final class Signal {
    private let session: URLSession
    private let socket: URLSessionWebSocketTask
    private let tx: SymmetricKey
    private let rx: SymmetricKey

    init(secret: String) throws {
        guard Self.validKey(secret) else { throw URLError(.userAuthenticationRequired) }
        func digest(_ role: String) -> SHA256.Digest {
            SHA256.hash(data: Data("scubadive/v1/\(role)/\(secret)".utf8))
        }
        let room = Self.hex(digest("room"))
        tx = SymmetricKey(data: digest("phone"))
        rx = SymmetricKey(data: digest("host"))
        guard let url = URL(string: "wss://scubadive.dev/signal/\(room)") else { throw URLError(.badURL) }
        var request = URLRequest(url: url, timeoutInterval: 25)
        request.setValue("https://scubadive.dev", forHTTPHeaderField: "Origin")
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        session = URLSession(configuration: config)
        socket = session.webSocketTask(with: request)
        socket.maximumMessageSize = 65536
    }

    static func validKey(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private static func hex<S: Sequence>(_ bytes: S) -> String where S.Element == UInt8 {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    func close() {
        socket.cancel(with: .normalClosure, reason: nil)
        session.invalidateAndCancel()
    }

    private func send(_ payload: [String: String]) async throws {
        let data = try JSONEncoder().encode(payload)
        // CryptoKit's combined representation is nonce || ciphertext || tag,
        // matching the browser's 12-byte IV followed by WebCrypto output.
        guard let packet = try AES.GCM.seal(data, using: tx).combined else {
            throw URLError(.cannotDecodeContentData)
        }
        try await socket.send(.string(packet.base64EncodedString()))
    }

    func negotiate(_ peer: RTCPeerConnection) async throws {
        socket.resume()
        guard case .string("paired") = try await socket.receive() else { throw URLError(.badServerResponse) }
        let nonce = Self.hex((0..<16).map { _ in UInt8.random(in: 0...255) })
        try await send(["type": "hello", "nonce": nonce])
        guard case let .string(text) = try await socket.receive(),
              let packet = Data(base64Encoded: text) else { throw URLError(.badServerResponse) }
        let data = try AES.GCM.open(AES.GCM.SealedBox(combined: packet), using: rx)
        let offer = try JSONDecoder().decode([String: String].self, from: data)
        guard offer["type"] == "offer", offer["echo"] == nonce,
              let echo = offer["nonce"], echo.utf8.count == 32, let sdp = offer["sdp"] else {
            throw URLError(.userAuthenticationRequired)
        }
        let media = sdp.split(whereSeparator: { $0.isNewline }).filter { $0.hasPrefix("m=") }
        guard media.count == 1, media.first?.hasPrefix("m=application ") == true else {
            throw URLError(.unsupportedURL)
        }
        let remote = RTCSessionDescription(type: .offer, sdp: sdp)
        try await withCheckedThrowingContinuation { (reply: CheckedContinuation<Void, Error>) in
            peer.setRemoteDescription(remote) { error in
                if let error { reply.resume(throwing: error) } else { reply.resume() }
            }
        }
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        let answer: RTCSessionDescription = try await withCheckedThrowingContinuation { reply in
            peer.answer(for: constraints) { description, error in
                if let description { reply.resume(returning: description) }
                else { reply.resume(throwing: error ?? URLError(.badServerResponse)) }
            }
        }
        try await withCheckedThrowingContinuation { (reply: CheckedContinuation<Void, Error>) in
            peer.setLocalDescription(answer) { error in
                if let error { reply.resume(throwing: error) } else { reply.resume() }
            }
        }
        // Both peers exchange complete SDP. If STUN is blocked, retain LAN
        // candidates rather than waiting indefinitely for another candidate.
        for _ in 0..<90 {
            if peer.iceGatheringState == .complete { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        guard let local = peer.localDescription else { throw URLError(.badServerResponse) }
        try await send(["type": "answer", "echo": echo, "sdp": local.sdp])
    }
}
