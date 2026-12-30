import AppKit
import InputMethodKit

@objc(DictaTrioInputController)
final class DictaTrioInputController: IMKInputController {
    static weak var active: DictaTrioInputController?
    private var reservation: VoiceReservation?

    override func activateServer(_ sender: Any!) {
        super.activateServer(sender)
        Self.active = self
        reservation = nil
        // Bare activation signal (no userInfo, no transcript) so DictaTrio wakes immediately.
        DistributedNotificationCenter.default().postNotificationName(
            VoiceBridge.activatedNotification,
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
    }

    override func deactivateServer(_ sender: Any!) {
        if Self.active === self { Self.active = nil }
        reservation = nil
        super.deactivateServer(sender)
    }

    // Pass hardware typing through without interpreting or storing any characters.
    override func handle(_ event: NSEvent!, client sender: Any!) -> Bool {
        reservation = nil
        return false
    }

    func respond(_ request: VoiceBridge.Request) -> UUID? {
        guard let client = client(), let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier == request.pid, let bundle = app.bundleIdentifier,
              client.bundleIdentifier() == bundle else { return nil }
        let range = client.selectedRange()
        guard range.location != NSNotFound, Self.active === self else { return nil }
        if request.id == nil && request.text == nil {
            reservation = VoiceReservation(pid: request.pid, selection: range)
            return reservation?.id
        }
        guard let pending = reservation, let text = request.text,
              pending.accepts(request, currentPID: app.processIdentifier, range: range),
              app.isActive else { return nil }
        reservation = nil
        client.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        return pending.id
    }
}

@main
enum VoiceInputMethod {
    private nonisolated static func handleConnection(_ peer: Int32) {
        defer { close(peer) }
        guard fcntl(peer, F_SETFL, 0) == 0,
              VoiceBridge.configure(peer, receiveTimeoutUs: 60_000_000, sendTimeoutUs: 1_000_000),
              VoiceBridge.authenticate(peer, expectedID: VoiceBridge.appID) else { return }

        var firstByte: UInt8 = 0
        guard recv(peer, &firstByte, 1, 0) == 1 else { return }

        if firstByte == VoiceBridge.persistentMagic {
            while true {
                guard let frame = VoiceBridge.receivePersistentBodyAfterMagic(peer),
                      let request = try? JSONDecoder().decode(VoiceBridge.Request.self, from: frame) else { return }
                let response = DispatchQueue.main.sync { DictaTrioInputController.active?.respond(request) }
                let payload = response.map { Data($0.uuidString.utf8) }
                guard VoiceBridge.sendPersistentReply(payload, fd: peer) else { return }
                var nextMagic: UInt8 = 0
                guard recv(peer, &nextMagic, 1, 0) == 1, nextMagic == VoiceBridge.persistentMagic else { return }
            }
        } else {
            // Backward-compatible legacy one-shot request path.
            _ = VoiceBridge.configure(peer)
            guard let frame = VoiceBridge.readExactBodyAfterFirstByte(firstByte, fd: peer),
                  let request = try? JSONDecoder().decode(VoiceBridge.Request.self, from: frame) else { return }
            let response = DispatchQueue.main.sync { DictaTrioInputController.active?.respond(request) }
            if let response { _ = VoiceBridge.sendFrame(Data(response.uuidString.utf8), fd: peer) }
        }
    }

    @MainActor static func main() {
        let app = NSApplication.shared
        guard let name = Bundle.main.infoDictionary?["InputMethodConnectionName"] as? String,
              let server = IMKServer(name: name, bundleIdentifier: VoiceBridge.inputID) else { return }
        try? FileManager.default.createDirectory(at: VoiceBridge.directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }
        defer { close(fd) }
        unlink(VoiceBridge.path)
        guard VoiceBridge.address({ bind(fd, $0, $1) }) == 0,
              chmod(VoiceBridge.path, 0o600) == 0, listen(fd, 8) == 0,
              fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { return }
        let acceptQueue = DispatchQueue(label: "DictaTrio.VoiceInput.Accept")
        let clientQueue = DispatchQueue(label: "DictaTrio.VoiceInput.Client", qos: .userInitiated, attributes: .concurrent)
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: acceptQueue)
        source.setEventHandler {
            while true {
                let peer = accept(fd, nil, nil)
                guard peer >= 0 else { break }
                clientQueue.async { handleConnection(peer) }
            }
        }
        source.resume()
        withExtendedLifetime((server, source)) { app.run() }
    }
}
