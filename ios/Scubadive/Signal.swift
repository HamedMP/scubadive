import CryptoKit
import Foundation
@preconcurrency import WebRTC

/// One encrypted offer/answer exchange. Only a digest of the invitation is
/// sent in the URL. The two AES keys deliberately have different domains.
@MainActor
final class Signal {
    private struct Candidate: Codable {
        let candidate: String
        let sdpMid: String?
        let sdpMLineIndex: Int32?
    }

    private struct Message: Codable {
        let type: String
        var nonce: String?
        var echo: String?
        var sdp: String?
        var trickle: Bool?
        var candidate: Candidate?
    }

    private let session: URLSession
    private let socket: URLSessionWebSocketTask
    private let tx: SymmetricKey
    private let rx: SymmetricKey
    // The delegate may fire before setLocalDescription returns. Use a single
    // consumer started after the answer, bounded below the room packet limit.
    private let localICE = AsyncStream<Candidate>.makeStream(bufferingPolicy: .bufferingOldest(120))
    private var sending: Task<Void, Never>?
    private var receiving: Task<Void, Never>?
    private var closed = false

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
        closed = true
        localICE.continuation.finish()
        sending?.cancel()
        receiving?.cancel()
        sending = nil
        receiving = nil
        socket.cancel(with: .normalClosure, reason: nil)
        session.invalidateAndCancel()
    }

    func generated(_ candidate: RTCIceCandidate) {
        guard !closed, !candidate.sdp.isEmpty else { return }
        localICE.continuation.yield(Candidate(candidate: candidate.sdp, sdpMid: candidate.sdpMid,
                                              sdpMLineIndex: candidate.sdpMLineIndex))
    }

    private func send(_ payload: Message) async throws {
        guard !closed else { throw CancellationError() }
        let data = try JSONEncoder().encode(payload)
        // CryptoKit's combined representation is nonce || ciphertext || tag,
        // matching the browser's 12-byte IV followed by WebCrypto output.
        guard let packet = try AES.GCM.seal(data, using: tx).combined else {
            throw URLError(.cannotDecodeContentData)
        }
        try await socket.send(.string(packet.base64EncodedString()))
    }

    private func receive() async throws -> Message {
        guard case let .string(text) = try await socket.receive(),
              let packet = Data(base64Encoded: text) else { throw URLError(.badServerResponse) }
        let data = try AES.GCM.open(AES.GCM.SealedBox(combined: packet), using: rx)
        return try JSONDecoder().decode(Message.self, from: data)
    }

    private func exchangeICE(_ peer: RTCPeerConnection, nonce: String, echo: String) {
        sending = Task {
            for await candidate in localICE.stream {
                guard !Task.isCancelled, !closed else { return }
                do { try await send(Message(type: "ice", echo: echo, candidate: candidate)) }
                catch { return }
            }
        }
        receiving = Task {
            // The browser closes signaling as soon as its channels open.
            // A socket close here need not invalidate an established route.
            while !Task.isCancelled, !closed, let message = try? await receive() {
                guard !closed, message.type == "ice", message.echo == nonce,
                      let route = message.candidate, !route.candidate.isEmpty,
                      (route.sdpMLineIndex ?? 0) == 0 else { continue }
                // This session negotiated exactly one application m-line.
                let candidate = RTCIceCandidate(sdp: route.candidate, sdpMLineIndex: 0, sdpMid: route.sdpMid)
                await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                    // Skip an unsupported route without dropping other candidates.
                    peer.add(candidate) { _ in done.resume() }
                }
            }
        }
    }

    func negotiate(_ peer: RTCPeerConnection) async throws {
        socket.resume()
        guard case .string("paired") = try await socket.receive() else { throw URLError(.badServerResponse) }
        let nonce = Self.hex((0..<16).map { _ in UInt8.random(in: 0...255) })
        try await send(Message(type: "hello", nonce: nonce, trickle: true))
        let offer = try await receive()
        guard offer.type == "offer", offer.echo == nonce,
              let echo = offer.nonce, echo.utf8.count == 32, let sdp = offer.sdp else {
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
        if offer.trickle == true {
            try await send(Message(type: "answer", echo: echo, sdp: answer.sdp, trickle: true))
            guard !closed else { throw CancellationError() }
            exchangeICE(peer, nonce: nonce, echo: echo)
            return
        }
        // Legacy hosts require a complete SDP. Bound the wait for blocked STUN.
        localICE.continuation.finish()
        for _ in 0..<90 {
            guard !closed else { throw CancellationError() }
            if peer.iceGatheringState == .complete { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        guard let local = peer.localDescription else { throw URLError(.badServerResponse) }
        try await send(Message(type: "answer", echo: echo, sdp: local.sdp))
    }
}
