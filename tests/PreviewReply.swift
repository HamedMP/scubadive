
extension LiveSession {
    func previewReply() {
        phase = .talking
        textMode = false
        readMode = true
        status = "Listening"
        spoken = "I circled the fish on your screen."
    }
}
