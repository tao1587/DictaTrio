import Foundation
import Security
import Darwin

/// The input method holds this short-lived reservation. It contains no document text.
nonisolated struct VoiceReservation: Equatable, Sendable {
    let id = UUID()
    let pid: pid_t
    let selection: NSRange

    func accepts(_ request: VoiceBridge.Request, currentPID: pid_t, range: NSRange) -> Bool {
        pid == currentPID && request.pid == pid && request.id == id && range == selection &&
            range.location != NSNotFound && request.text?.isEmpty == false
    }
}

/// Bounded, authenticated IPC between DictaTrio and LiveBuddyVoice.
/// Uses a persistent authenticated Unix socket with length-prefixed framing (`0x01`),
/// while staying 100% backward-compatible with legacy one-shot frames.
/// No transcript is ever placed in notifications, files or argv.
nonisolated enum VoiceBridge {
    // Retain the signed identities and socket location used by existing installations.
    static let appID = "com.dotsdev.LiveBuddy"
    static let inputID = "com.dotsdev.inputmethod.LiveBuddyVoice"
    static let activatedNotification = Notification.Name("com.dotsdev.LiveBuddy.voiceInputActivated")
    static let directory = URL.applicationSupportDirectory.appending(path: "LiveBuddy")
    static let path = directory.appending(path: "voice.sock").path
    static let maxSize = 512 * 1024
    static let persistentMagic: UInt8 = 0x01

    struct Request: Codable, Sendable {
        let pid: pid_t
        var id: UUID?
        var text: String?
    }

    private final class AuthCache: @unchecked Sendable {
        private struct PeerKey: Hashable {
            let token: Data
            let expectedID: String
        }
        private let lock = NSLock()
        private var ownCertData: Data?
        private var verifiedPeers: [PeerKey: Date] = [:]
        private let ttlSeconds: TimeInterval = 60

        func ownLeafCertificateData() -> Data? {
            lock.lock()
            if let cached = ownCertData {
                lock.unlock()
                return cached
            }
            lock.unlock()

            var own: SecCode?
            guard SecCodeCopySelf([], &own) == errSecSuccess, let own,
                  let cert = extractIdentity(own)?.1 else { return nil }
            lock.lock()
            ownCertData = cert
            lock.unlock()
            return cert
        }

        func isPeerVerified(token: Data, expectedID: String) -> Bool {
            let key = PeerKey(token: token, expectedID: expectedID)
            let now = Date()
            lock.lock()
            defer { lock.unlock() }
            if let exp = verifiedPeers[key], exp > now {
                return true
            }
            verifiedPeers.removeValue(forKey: key)
            return false
        }

        func markPeerVerified(token: Data, expectedID: String) {
            let key = PeerKey(token: token, expectedID: expectedID)
            let now = Date()
            lock.lock()
            if verifiedPeers.count >= 16 {
                verifiedPeers = verifiedPeers.filter { $0.value > now }
            }
            verifiedPeers[key] = now.addingTimeInterval(ttlSeconds)
            lock.unlock()
        }

        func extractIdentity(_ code: SecCode) -> (String, Data)? {
            var info: CFDictionary?
            var disk: SecStaticCode?
            guard SecCodeCopyStaticCode(code, [], &disk) == errSecSuccess, let disk,
                  SecCodeCopySigningInformation(disk, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
                  let fields = info as? [String: Any],
                  let id = fields[kSecCodeInfoIdentifier as String] as? String,
                  let cert = (fields[kSecCodeInfoCertificates as String] as? [SecCertificate])?.first else { return nil }
            return (id, SecCertificateCopyData(cert) as Data)
        }
    }

    private final class PersistentPool: @unchecked Sendable {
        private let lock = NSLock()
        private var fd: Int32 = -1
        private var persistentConfirmed = false
        private var legacyFallbackUntil = Date.distantPast

        func exchange(_ message: Data) -> UUID? {
            lock.lock()
            defer { lock.unlock() }

            if Date() < legacyFallbackUntil {
                return legacyExchangeLocked(message)
            }

            // Try existing persistent authenticated connection first.
            if fd >= 0 {
                if sendPersistentRequest(message, fd: fd) {
                    let (ok, reply) = receivePersistentReply(fd)
                    if ok {
                        return reply.flatMap { String(data: $0, encoding: .utf8) }.flatMap(UUID.init(uuidString:))
                    }
                }
                close(fd)
                fd = -1
            }

            // Connect a fresh authenticated persistent socket.
            let fresh = socket(AF_UNIX, SOCK_STREAM, 0)
            guard fresh >= 0 else { return nil }
            let initialTimeoutUs: Int32 = persistentConfirmed ? 1_000_000 : 120_000
            guard configure(fresh, receiveTimeoutUs: initialTimeoutUs, sendTimeoutUs: 1_000_000),
                  address({ connect(fresh, $0, $1) }) == 0,
                  authenticate(fresh, expectedID: inputID) else {
                close(fresh)
                return nil
            }

            if sendPersistentRequest(message, fd: fresh) {
                let (ok, reply) = receivePersistentReply(fresh)
                if ok {
                    if !persistentConfirmed {
                        persistentConfirmed = true
                        _ = configure(fresh, receiveTimeoutUs: 1_000_000, sendTimeoutUs: 1_000_000)
                    }
                    fd = fresh
                    return reply.flatMap { String(data: $0, encoding: .utf8) }.flatMap(UUID.init(uuidString:))
                }
            }

            // Peer closed or timed out (e.g., older LiveBuddyVoice binary expecting legacy one-shot EOF framing).
            close(fresh)
            if !persistentConfirmed {
                legacyFallbackUntil = Date().addingTimeInterval(10)
                return legacyExchangeLocked(message)
            }
            return nil
        }

        private func legacyExchangeLocked(_ message: Data) -> UUID? {
            let sock = socket(AF_UNIX, SOCK_STREAM, 0)
            guard sock >= 0 else { return nil }
            defer { close(sock) }
            guard configure(sock), address({ connect(sock, $0, $1) }) == 0,
                  authenticate(sock, expectedID: inputID),
                  sendFrame(message, fd: sock), let reply = receiveFrame(sock),
                  let value = String(data: reply, encoding: .utf8) else { return nil }
            return UUID(uuidString: value)
        }
    }

    private static let authCache = AuthCache()
    private static let pool = PersistentPool()

    static func exchange(_ request: Request) async -> UUID? {
        await Task.detached(priority: .userInitiated) { () -> UUID? in
            guard let message = try? JSONEncoder().encode(request) else { return nil }
            return pool.exchange(message)
        }.value
    }

    static func address(_ action: (UnsafePointer<sockaddr>, socklen_t) -> Int32) -> Int32 {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let bytes = path.utf8CString
        guard bytes.count <= MemoryLayout.size(ofValue: addr.sun_path) else { return -1 }
        withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: bytes.map { UInt8(bitPattern: $0) }) }
        return withUnsafePointer(to: &addr) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { action($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }

    static func configure(_ fd: Int32) -> Bool {
        configure(fd, receiveTimeoutUs: 1_000_000, sendTimeoutUs: 1_000_000)
    }

    static func configure(_ fd: Int32, receiveTimeoutUs: Int32, sendTimeoutUs: Int32) -> Bool {
        var flag: Int32 = 1
        var rcv = timeval(tv_sec: Int(receiveTimeoutUs / 1_000_000), tv_usec: receiveTimeoutUs % 1_000_000)
        var snd = timeval(tv_sec: Int(sendTimeoutUs / 1_000_000), tv_usec: sendTimeoutUs % 1_000_000)
        return setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &flag, socklen_t(MemoryLayout.size(ofValue: flag))) == 0 &&
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &rcv, socklen_t(MemoryLayout<timeval>.size)) == 0 &&
            setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &snd, socklen_t(MemoryLayout<timeval>.size)) == 0
    }

    // Match both the peer's signed identifier and the leaf certificate of this process.
    // Bind the check to the socket's audit token (which includes kernel-monotonic pidversion)
    // so PID reuse cannot substitute another process.
    static func authenticate(_ fd: Int32, expectedID: String) -> Bool {
        var user: uid_t = 0
        var group: gid_t = 0
        guard getpeereid(fd, &user, &group) == 0, user == geteuid() else { return false }
        var token = audit_token_t()
        var size = socklen_t(MemoryLayout.size(ofValue: token))
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &size) == 0 else { return false }
        let tokenData = Data(bytes: &token, count: Int(size))
        if authCache.isPeerVerified(token: tokenData, expectedID: expectedID) {
            return true
        }
        guard let localCert = authCache.ownLeafCertificateData() else { return false }
        let attributes = [kSecGuestAttributeAudit as String: tokenData]
        var peer: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, attributes as CFDictionary, [], &peer) == errSecSuccess,
              let peer, SecCodeCheckValidity(peer, [], nil) == errSecSuccess,
              let remote = authCache.extractIdentity(peer) else { return false }
        guard remote.0 == expectedID && remote.1 == localCert else { return false }
        authCache.markPeerVerified(token: tokenData, expectedID: expectedID)
        return true
    }

    // MARK: - Persistent Framed Protocol (0x01 + 4-byte BE length + payload)

    static func sendPersistentRequest(_ data: Data, fd: Int32) -> Bool {
        guard !data.isEmpty, data.count <= maxSize else { return false }
        var framed = Data(capacity: 5 + data.count)
        framed.append(persistentMagic)
        var beLen = UInt32(data.count).bigEndian
        withUnsafeBytes(of: &beLen) { framed.append(contentsOf: $0) }
        framed.append(data)
        return sendAll(framed, fd: fd)
    }

    static func receivePersistentBodyAfterMagic(_ fd: Int32) -> Data? {
        guard let lenData = receiveExact(4, fd: fd) else { return nil }
        let length = readBEUInt32(lenData)
        guard length > 0, length <= maxSize else { return nil }
        return receiveExact(length, fd: fd)
    }

    static func sendPersistentReply(_ data: Data?, fd: Int32) -> Bool {
        let count = data?.count ?? 0
        guard count <= maxSize else { return false }
        var framed = Data(capacity: 4 + count)
        var beLen = UInt32(count).bigEndian
        withUnsafeBytes(of: &beLen) { framed.append(contentsOf: $0) }
        if let data, !data.isEmpty { framed.append(data) }
        return sendAll(framed, fd: fd)
    }

    static func receivePersistentReply(_ fd: Int32) -> (ok: Bool, payload: Data?) {
        guard let lenData = receiveExact(4, fd: fd) else { return (false, nil) }
        let length = readBEUInt32(lenData)
        if length == 0 { return (true, nil) }
        guard length <= maxSize, let payload = receiveExact(length, fd: fd) else { return (false, nil) }
        return (true, payload)
    }

    static func receiveExact(_ count: Int, fd: Int32) -> Data? {
        guard count > 0, count <= maxSize else { return nil }
        var result = Data(count: count)
        let ok = result.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            var offset = 0
            while offset < count {
                let n = recv(fd, base.advanced(by: offset), count - offset, 0)
                if n <= 0 { return false }
                offset += n
            }
            return true
        }
        return ok ? result : nil
    }

    static func readExactBodyAfterFirstByte(_ firstByte: UInt8, fd: Int32) -> Data? {
        var data = Data([firstByte])
        var buffer = [UInt8](repeating: 0, count: 8192)
        while true {
            let n = recv(fd, &buffer, buffer.count, 0)
            if n == 0 { return data.isEmpty ? nil : data }
            guard n > 0, data.count + n <= maxSize else { return nil }
            data.append(buffer, count: n)
        }
    }

    private static func readBEUInt32(_ data: Data) -> Int {
        var value: UInt32 = 0
        _ = withUnsafeMutableBytes(of: &value) { data.copyBytes(to: $0, count: 4) }
        return Int(UInt32(bigEndian: value))
    }

    private static func sendAll(_ data: Data, fd: Int32) -> Bool {
        data.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return false }
            var offset = 0
            while offset < bytes.count {
                let n = send(fd, base.advanced(by: offset), bytes.count - offset, 0)
                guard n > 0 else { return false }
                offset += n
            }
            return true
        }
    }

    // MARK: - Legacy One-Shot Framing (Preserved for Backward Compatibility & Tests)

    static func sendFrame(_ data: Data, fd: Int32) -> Bool {
        guard !data.isEmpty, data.count <= maxSize else { return false }
        return sendAll(data, fd: fd) && shutdown(fd, SHUT_WR) == 0
    }

    static func receiveFrame(_ fd: Int32) -> Data? {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 8192)
        while true {
            let n = recv(fd, &buffer, buffer.count, 0)
            if n == 0 { return data.isEmpty ? nil : data }
            guard n > 0, data.count + n <= maxSize else { return nil }
            data.append(buffer, count: n)
        }
    }
}
