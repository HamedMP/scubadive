import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The helper owns one device session. No model-controlled paths, endpoints,
/// pairing data or process arguments. Never forward a phone request to Mac input.
@MainActor final class LiveIPhone {
    typealias JSON = [String: Any]
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
        init(_ text: String = "iPhone disconnected. Check the last action before retrying.") { message = text }
    }

    private static var helper: URL? {
        Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("ScubadivePhone")
    }
    static var installed: Bool { helper.map { FileManager.default.isExecutableFile(atPath: $0.path) } == true }

    let handsFree: Bool
    private var setup: JSON
    private let process = Process()
    private let input = Pipe(), output = Pipe()
    private let queue = DispatchQueue(label: "dev.scubadive.iphone")
    private var lastFrame = 0
    private var image: NSImage?
    private var sending = false
    private var stopped = false

    init(endpoint: String, record: Data, handsFree: Bool) {
        self.handsFree = handsFree
        setup = ["endpoint": endpoint, "pairing": record.base64EncodedString()]
    }

    func connect() async throws {
        guard let helper = Self.helper, !stopped else { throw Failure() }
        process.executableURL = helper
        process.environment = ["PATH": "/usr/bin:/bin", "TMPDIR": NSTemporaryDirectory(), "HOME": NSHomeDirectory()]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        defer { setup.removeAll() }
        let reply = try await request(setup)
        guard reply["ready"] as? Bool == true else { throw Failure() }
    }

    func stop() {
        stopped = true
        image = nil
        setup.removeAll()
        if sending && process.isRunning { process.terminate() }
        try? input.fileHandleForWriting.close()
    }

    private func request(_ value: JSON) async throws -> JSON {
        try Task.checkCancellation()
        guard !sending, !stopped, process.isRunning else { throw Failure() }
        sending = true
        defer { sending = false }
        let bytes = try JSONSerialization.data(withJSONObject: value) + Data([10])
        let reader = output.fileHandleForReading, writer = input.fileHandleForWriting
        let data: Data = try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    try writer.write(contentsOf: bytes)
                    var reply = Data()
                    while let chunk = try reader.read(upToCount: 65536), !chunk.isEmpty {
                        reply.append(chunk)
                        guard reply.count <= 23 * 1024 * 1024 else { break }
                        if reply.last == 10 { continuation.resume(returning: reply); return }
                    }
                } catch {}
                continuation.resume(throwing: Failure())
            }
        }
        try Task.checkCancellation()
        guard !stopped, let reply = try? JSONSerialization.jsonObject(with: data) as? JSON else { throw Failure() }
        if let message = reply["error"] as? String { throw Failure(message) }
        return reply
    }

    func review(_ input: JSON) throws -> (String, String, LiveDesktop.Preview) {
        guard let action = input["action"] as? String, let text = input["text"] as? String,
              let image, input["frame_id"] as? Int == lastFrame else { throw Failure("Refresh the iPhone view.") }
        let title = action.replacingOccurrences(of: "_", with: " ").capitalized + " on iPhone?"
        var points = [CGPoint?]()
        if !["launch","home","type"].contains(action) {
            for prefix in action == "swipe" ? ["", "end_"] : [""] {
                guard let x = input[prefix + "x"] as? Int, let y = input[prefix + "y"] as? Int,
                      CGFloat(x) < image.size.width, CGFloat(y) < image.size.height else { throw Failure() }
                points.append(CGPoint(x: CGFloat(x) / image.size.width, y: CGFloat(y) / image.size.height))
            }
        }
        return (title, text.isEmpty ? "Only this step on your iPhone." : text,
                .init(image: image, points: points, labels: title, expires: .now.advanced(by: .seconds(45))))
    }

    func perform(_ input: JSON, id: String) async throws -> JSON {
        let observing = input["action"] as? String == "observe"
        if !observing { _ = try review(input) }
        image = nil
        let reply = try await request(input)
        guard let generation = reply["frame_id"] as? Int, generation == lastFrame + 1,
              let encoded = reply["png"] as? String, let png = Data(base64Encoded: encoded),
              let rep = NSBitmapImageRep(data: png),
              let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.62]),
              jpeg.count <= 2 * 1024 * 1024, let preview = NSImage(data: jpeg) else { throw Failure() }
        preview.size = NSSize(width: rep.pixelsWide, height: rep.pixelsHigh)
        image = preview
        lastFrame = generation
        return LiveProtocol.result(id, jpeg: jpeg, frameID: generation, width: rep.pixelsWide,
                                   height: rep.pixelsHigh, applied: !observing)
    }
}

struct IPhoneSetup: View {
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var record: Data?
    @State private var error = ""
    @State private var handsFree = false
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                DiveMark(width: 32)
                Text("Control iPhone from Mac").font(.title2.bold())
                Spacer()
                Text("Preview").font(.caption.bold()).padding(.horizontal, 9).padding(.vertical, 4)
                    .background(Color.diveSun, in: Capsule())
            }
            Text("Requires Developer Mode and a Praefectus pairing file. To control your Mac from the companion app, cancel and use the Phone tab.")
            VStack(alignment: .leading, spacing: 6) {
                Text("RemotePairing address").font(.headline)
                TextField("Local IP and port", text: $address).textFieldStyle(.roundedBorder)
                    .accessibilityLabel("RemotePairing address")
            }
            Button(record == nil ? "Choose pairing file…" : "Pairing file selected · Change…") {
                let panel = NSOpenPanel()
                panel.allowedContentTypes = [.propertyList]
                guard panel.runModal() == .OK, let url = panel.url else { return }
                record = nil
                guard let file = try? FileHandle(forReadingFrom: url) else { error = "Cannot open file."; return }
                defer { try? file.close() }
                guard let data = try? file.read(upToCount: 65537), (1...65536).contains(data.count) else {
                    error = "Choose a pairing plist up to 64 KB."; return
                }
                record = data
                error = ""
            }
            if !error.isEmpty { Text(error).foregroundStyle(.red) }
            Toggle("Hands-free for this call", isOn: $handsFree)
            Text("OpenAI receives the full iPhone screen at each step. Mac app exclusions don’t apply. Hands-free skips reviews. Stop Live to disconnect, or the call ends after 15 minutes.")
                .font(.callout).foregroundStyle(Color.diveInk.opacity(0.85))
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Start iPhone Live") {
                    guard let record else { return }
                    let device = LiveIPhone(endpoint: address.trimmingCharacters(in: .whitespacesAndNewlines),
                                            record: record, handsFree: handsFree)
                    dismiss()
                    ScubadiveHome.shared.startLive(iPhone: device)
                }.disabled(record == nil || address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .buttonStyle(.borderedProminent)
            }
        }
        .frame(width: 410).padding(24).multilineTextAlignment(.leading)
        .foregroundStyle(Color.diveInk).tint(Color.diveLink)
        .background(LinearGradient(colors: [Color(red: 0.88, green: 0.95, blue: 1), .white],
                                   startPoint: .top, endPoint: .bottom))
        .preferredColorScheme(.light)
    }
}
