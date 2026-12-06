// Copyright 2026 Phinomenon Inc.
//
// Use of this source code is governed by an Apache license that can be
// found in the LICENSE file.

import Foundation
import Network
import CryptoKit
import Combine

/// Fork: sends tabs between Phi+ and Psi on a phone, over the local network.
/// No account, no relay, nothing leaves the network.
///
/// Phi+ advertises `_phiplus-bridge._tcp` and answers three requests:
/// `POST /pair` (the six-digit code it is showing, answered with a shared
/// key), `POST /tabs` (signed: tabs from the phone) and `POST /inbox`
/// (signed: Psi, while it is open, keeps one of these waiting; a send from
/// here answers it at once, and with no phone waiting tabs wait for the next
/// one). Phi+ never connects out to the phone, so it doesn't depend on
/// macOS's Local Network permission. A signed request carries `X-Psi-Time`
/// (Unix seconds) and `X-Psi-Sig`, the hex HMAC-SHA256 of "time\nbody" under
/// the key's UTF-8 bytes; each signature is taken once.
///
/// Idle cost: the listener runs only once paired (or while a code is shown),
/// and holds at most one waiting request. All socket work is on a utility
/// queue.
@MainActor
final class ForkTabBridge: ObservableObject {
    static let shared = ForkTabBridge()

    nonisolated static let macService = "_phiplus-bridge._tcp"
    nonisolated private static let maxBody = 128 * 1024
    nonisolated private static let maxTabs = 50
    private static let codeLifetime: TimeInterval = 5 * 60
    private static let maxCodeAttempts = 5
    /// How long a waiting request from Psi is held before it is answered
    /// empty (Psi then asks again).
    private static let inboxWait: Duration = .seconds(25)
    /// The listener keeps its port across launches, so Psi finds it again
    /// without looking.
    private static let portKey = "fork.tabBridge.port"

    /// The paired phone's name (its model, as Psi reports it), or nil.
    @Published private(set) var pairedPhone: String?
    /// The code shown while pairing, and when it stops working.
    @Published private(set) var pairingCode: String?
    @Published private(set) var pairingExpiry: Date?
    /// Whether the paired phone has Psi open on this network right now.
    @Published private(set) var phoneReachable = false
    /// Tabs waiting for Psi to be opened on the phone.
    @Published private(set) var queuedCount = 0

    private var key: String?
    private var codeAttempts = 0
    private var listener: NWListener?
    private var outbox: [[String: String]] = []
    private var waiter: NWConnection?
    private var waiterTimeout: Task<Void, Never>?
    private var reachabilityCheck: Task<Void, Never>?
    private var recentSignatures: [String: Date] = [:]
    nonisolated private let queue = DispatchQueue(label: "phi.fork.tabBridge", qos: .utility)

    /// Set once, on `queue`: a request has fully arrived.
    private final class Once: @unchecked Sendable {
        var isDone = false
    }

    private init() {
        if let stored = Self.loadPairing() {
            pairedPhone = stored.phone
            key = stored.key
        }
    }

    /// At launch: listens if paired, so tabs from the phone can arrive.
    func start() {
        updateListener()
    }

    // MARK: Pairing

    /// Shows a fresh code; the phone types it to pair. Lasts five minutes or
    /// five wrong tries.
    func beginPairing() {
        var number: UInt32 = 0
        _ = SecRandomCopyBytes(kSecRandomDefault, MemoryLayout<UInt32>.size, &number)
        pairingCode = String(format: "%06u", number % 1_000_000)
        pairingExpiry = Date().addingTimeInterval(Self.codeLifetime)
        codeAttempts = 0
        updateListener()
    }

    func endPairing() {
        pairingCode = nil
        pairingExpiry = nil
        updateListener()
    }

    func unpair() {
        pairedPhone = nil
        key = nil
        outbox = []
        queuedCount = 0
        if let waiter {
            clearWaiter()
            waiter.cancel()
        }
        phoneReachable = false
        Self.savePairing(nil)
        updateListener()
    }

    private var codeIsLive: Bool {
        guard pairingCode != nil, let pairingExpiry else { return false }
        return pairingExpiry > Date() && codeAttempts < Self.maxCodeAttempts
    }

    // MARK: Sending (Mac to phone)

    enum SendResult {
        /// Psi was waiting and has them.
        case sent
        /// No phone waiting: they go when Psi is next opened.
        case queued
        case notPaired
    }

    /// Sends `tabs` (url, title) to the paired phone: at once if Psi is open
    /// there, otherwise when it next is (while Phi+ stays open).
    func send(_ tabs: [(url: String, title: String)], done: @escaping (SendResult) -> Void) {
        guard key != nil else { return done(.notPaired) }
        outbox.append(contentsOf: tabs.map { ["url": $0.url, "title": $0.title] })
        if outbox.count > Self.maxTabs { outbox.removeFirst(outbox.count - Self.maxTabs) }
        queuedCount = outbox.count
        guard waiter != nil else { return done(.queued) }
        deliver { done($0 ? .sent : .queued) }
    }

    /// Answers the waiting phone with the outbox. If the answer can't be
    /// sent, the tabs go back to wait for the next request.
    private func deliver(_ done: ((Bool) -> Void)? = nil) {
        guard let connection = waiter else {
            done?(false)
            return
        }
        clearWaiter()
        let tabs = outbox
        outbox = []
        queuedCount = 0
        let body = try? JSONSerialization.data(withJSONObject: ["tabs": tabs])
        Self.respond(connection, status: 200, body: body) { [weak self] ok in
            Task { @MainActor in
                guard let self else { return }
                if !ok {
                    self.outbox.insert(contentsOf: tabs, at: 0)
                    self.queuedCount = self.outbox.count
                }
                done?(ok)
            }
        }
    }

    /// Psi asks for tabs and waits. Answered at once if any are waiting,
    /// otherwise held until a send or the time limit.
    private func handleInbox(_ request: Request, on connection: NWConnection) {
        guard verify(request) else { return Self.respond(connection, status: 401, body: nil) }
        if let old = waiter {
            clearWaiter()
            Self.respond(old, status: 200, body: Self.noTabs)
        }
        reachabilityCheck?.cancel()
        waiter = connection
        phoneReachable = true
        if !outbox.isEmpty { return deliver() }
        // Psi drops the request when it goes to the background.
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { [weak self] _, _, isComplete, error in
            guard isComplete || error != nil else { return }
            Task { @MainActor in
                guard let self, self.waiter === connection else { return }
                self.clearWaiter()
                connection.cancel()
            }
        }
        waiterTimeout = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.inboxWait)
            guard !Task.isCancelled, let self, self.waiter === connection else { return }
            self.clearWaiter()
            Self.respond(connection, status: 200, body: Self.noTabs)
        }
    }

    /// The phone counts as reachable until it has gone a few seconds without
    /// asking again.
    private func clearWaiter() {
        waiter = nil
        waiterTimeout?.cancel()
        waiterTimeout = nil
        reachabilityCheck?.cancel()
        reachabilityCheck = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, let self, self.waiter == nil else { return }
            self.phoneReachable = false
        }
    }

    nonisolated private static let noTabs = Data(#"{"tabs":[]}"#.utf8)

    // MARK: Listening (phone to Mac)

    private func updateListener() {
        let wanted = pairedPhone != nil || pairingCode != nil
        if wanted, listener == nil {
            let saved = UserDefaults.standard.integer(forKey: Self.portKey)
            do {
                let listener: NWListener
                if saved > 0, saved <= Int(UInt16.max), let port = NWEndpoint.Port(rawValue: UInt16(saved)) {
                    listener = try NWListener(using: .tcp, on: port)
                } else {
                    listener = try NWListener(using: .tcp)
                }
                listener.service = NWListener.Service(name: Self.macName, type: Self.macService)
                listener.newConnectionHandler = { [weak self] connection in
                    self?.accept(connection)
                }
                listener.stateUpdateHandler = { [weak self, weak listener] state in
                    switch state {
                    case .ready:
                        if let port = listener?.port?.rawValue {
                            Task { @MainActor in UserDefaults.standard.set(Int(port), forKey: Self.portKey) }
                        }
                    case .failed:
                        Task { @MainActor in
                            guard let self, self.listener === listener else { return }
                            self.listener?.cancel()
                            self.listener = nil
                            // The old port is taken: take any other.
                            if saved > 0 {
                                UserDefaults.standard.removeObject(forKey: Self.portKey)
                                self.updateListener()
                            }
                        }
                    default:
                        break
                    }
                }
                listener.start(queue: queue)
                self.listener = listener
            } catch {
                AppLogError("[ForkTabBridge] listener failed: \(error)")
                if saved > 0 {
                    UserDefaults.standard.removeObject(forKey: Self.portKey)
                    updateListener()
                }
            }
        } else if !wanted, let listener {
            listener.cancel()
            self.listener = nil
        }
    }

    private static var macName: String {
        Host.current().localizedName ?? "Mac"
    }

    nonisolated private func accept(_ connection: NWConnection) {
        let arrived = Once()
        connection.start(queue: queue)
        receive(on: connection, buffer: Data(), arrived: arrived)
        // A request that never completes is dropped. (A whole one may be
        // held: Psi's waiting request.)
        queue.asyncAfter(deadline: .now() + 5) { if !arrived.isDone { connection.cancel() } }
    }

    nonisolated private func receive(on connection: NWConnection, buffer: Data, arrived: Once) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] chunk, _, isComplete, error in
            guard let self else { return connection.cancel() }
            var buffer = buffer
            if let chunk { buffer.append(chunk) }
            guard buffer.count <= Self.maxBody + 4096 else {
                return Self.respond(connection, status: 413, body: nil)
            }
            if let request = Self.parse(buffer) {
                arrived.isDone = true
                Task { @MainActor in self.handle(request, on: connection) }
            } else if isComplete || error != nil {
                connection.cancel()
            } else {
                self.receive(on: connection, buffer: buffer, arrived: arrived)
            }
        }
    }

    private struct Request {
        let line: String
        let headers: [String: String]
        let body: String
    }

    /// A whole request once its headers and Content-Length bytes are in.
    nonisolated private static func parse(_ data: Data) -> Request? {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)),
              let head = String(data: data[..<end.lowerBound], encoding: .utf8) else { return nil }
        var lines = head.components(separatedBy: "\r\n")
        let line = lines.removeFirst()
        var headers: [String: String] = [:]
        for header in lines {
            guard let colon = header.firstIndex(of: ":") else { continue }
            headers[header[..<colon].trimmingCharacters(in: .whitespaces).lowercased()] =
                header[header.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let length = Int(headers["content-length"] ?? "0") ?? 0
        let bodyStart = end.upperBound
        guard length >= 0, length <= maxBody, data.count - bodyStart >= length else { return nil }
        let body = String(data: data[bodyStart..<(bodyStart + length)], encoding: .utf8) ?? ""
        return Request(line: line, headers: headers, body: body)
    }

    private func handle(_ request: Request, on connection: NWConnection) {
        if request.line.hasPrefix("POST /inbox ") { return handleInbox(request, on: connection) }
        let (status, body): (Int, Data?)
        if request.line.hasPrefix("POST /pair ") {
            (status, body) = handlePair(request)
        } else if request.line.hasPrefix("POST /tabs ") {
            (status, body) = handleTabs(request)
        } else {
            (status, body) = (404, nil)
        }
        Self.respond(connection, status: status, body: body)
    }

    /// Signed with the paired key, recent, and not seen before.
    private func verify(_ request: Request) -> Bool {
        guard let key, let time = request.headers["x-psi-time"], let seconds = TimeInterval(time),
              abs(Date().timeIntervalSince1970 - seconds) <= 120,
              let signature = request.headers["x-psi-sig"],
              Self.sign(key: key, time: time, body: request.body).utf8.elementsEqual(signature.utf8)
        else { return false }
        let now = Date()
        recentSignatures = recentSignatures.filter { now.timeIntervalSince($0.value) < 240 }
        guard recentSignatures[signature] == nil else { return false }
        recentSignatures[signature] = now
        return true
    }

    private func handlePair(_ request: Request) -> (Int, Data?) {
        guard codeIsLive, let code = pairingCode,
              let json = try? JSONSerialization.jsonObject(with: Data(request.body.utf8)) as? [String: Any],
              let sent = json["code"] as? String else { return (403, nil) }
        guard sent == code else {
            codeAttempts += 1
            return (403, nil)
        }
        let device = (json["device"] as? String).map { String($0.prefix(60)) } ?? "Phone"
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let newKey = Data(bytes).base64EncodedString()
        key = newKey
        pairedPhone = device
        Self.savePairing((phone: device, key: newKey))
        pairingCode = nil
        pairingExpiry = nil
        let reply = try? JSONSerialization.data(withJSONObject: ["key": newKey, "name": Self.macName])
        return (200, reply)
    }

    private func handleTabs(_ request: Request) -> (Int, Data?) {
        guard verify(request) else { return (401, nil) }
        guard let json = try? JSONSerialization.jsonObject(with: Data(request.body.utf8)) as? [String: Any],
              let tabs = json["tabs"] as? [[String: Any]] else { return (400, nil) }
        let urls = tabs.prefix(Self.maxTabs).compactMap { $0["url"] as? String }
            .filter { $0.hasPrefix("https://") || $0.hasPrefix("http://") }
        open(urls)
        return (200, nil)
    }

    /// Phone tabs open in new tabs of the window last used, never a private
    /// one; the first is brought to the front.
    private func open(_ urls: [String]) {
        guard !urls.isEmpty else { return }
        let manager = SpaceSessionControllersManager.shared
        let state = [manager.activeWindowController?.browserState].compactMap { $0 }
            .first { !$0.isIncognito }
            ?? manager.forkAllControllers.map(\.browserState).first { !$0.isIncognito }
        guard let state else { return }
        for (index, url) in urls.enumerated() {
            state.createTab(url, focusAfterCreate: index == 0)
        }
    }

    nonisolated private static func respond(_ connection: NWConnection, status: Int, body: Data?,
                                            sent: (@Sendable (Bool) -> Void)? = nil) {
        let reason = [200: "OK", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden",
                      404: "Not Found", 413: "Payload Too Large"][status] ?? "Error"
        var data = Data(("HTTP/1.1 \(status) \(reason)\r\nContent-Type: application/json\r\n"
            + "Content-Length: \(body?.count ?? 0)\r\nConnection: close\r\n\r\n").utf8)
        if let body { data.append(body) }
        connection.send(content: data, completion: .contentProcessed { error in
            sent?(error == nil)
            connection.cancel()
        })
    }

    nonisolated private static func sign(key: String, time: String, body: String) -> String {
        let mac = HMAC<SHA256>.authenticationCode(for: Data("\(time)\n\(body)".utf8),
                                                  using: SymmetricKey(data: Data(key.utf8)))
        return mac.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Storage

    /// The pairing lives in its own file, readable only by this user, out of
    /// the preferences plist.
    private static var pairingFile: URL? {
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
              let bundle = Bundle.main.bundleIdentifier else { return nil }
        return support.appendingPathComponent(bundle, isDirectory: true).appendingPathComponent("tab-bridge.json")
    }

    private static func loadPairing() -> (phone: String, key: String)? {
        guard let file = pairingFile, let data = try? Data(contentsOf: file),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: String],
              let phone = json["phone"], let key = json["key"] else { return nil }
        return (phone, key)
    }

    private static func savePairing(_ pairing: (phone: String, key: String)?) {
        guard let file = pairingFile else { return }
        guard let pairing else {
            try? FileManager.default.removeItem(at: file)
            return
        }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONSerialization.data(withJSONObject: ["phone": pairing.phone, "key": pairing.key])
            try data.write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        } catch {
            AppLogError("[ForkTabBridge] couldn't save the pairing: \(error)")
        }
    }
}
