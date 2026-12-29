import CryptoKit
import Foundation
import MultipeerConnectivity

/// What two phones tell each other. Text travels, never sound.
struct PeerMessage: Codable, Sendable {
    var kind: String        // "hello", "phrase", "level", "speaking", "bye"
    var lang: String?       // hello, phrase: the sender's language
    var text: String?       // phrase: what the sender said, in the sender's language
    var level: Float?       // level: how loud the sender's microphone hears speech, dB
    var on: Bool?           // speaking: the sender's loudspeaker is talking
}

enum LinkState: Sendable {
    case connecting
    case connected
    case lost
}

/// A direct link between two iPhones (Bluetooth and peer-to-peer Wi-Fi, no internet).
/// The host shows a code; only a phone that knows the code is let in.
/// `host`, `join` and `stop` are called on the main thread; `send` from any.
final class PeerLink: NSObject, @unchecked Sendable, MCSessionDelegate, MCNearbyServiceAdvertiserDelegate,
    MCNearbyServiceBrowserDelegate {
    private static let service = "tolmach-duo"

    private let me = MCPeerID(displayName: "Tolmach-\(Int.random(in: 1000...9999))")
    private let lock = NSLock()
    private var session: MCSession?
    private var connected = false
    private var advertiser: MCNearbyServiceAdvertiser?
    private var browser: MCNearbyServiceBrowser?
    private var code = ""
    private var hostPeer: MCPeerID?
    private var retries = 0

    /// Called on the main thread.
    var onState: (@MainActor (LinkState) -> Void)?
    var onMessage: (@MainActor (PeerMessage) -> Void)?

    func host(code: String) {
        stop()
        self.code = code
        makeSession()
        // The code itself is not broadcast: only a short fingerprint, so the guest can tell hosts apart.
        let advertiser = MCNearbyServiceAdvertiser(peer: me, discoveryInfo: ["t": Self.tag(code)], serviceType: Self.service)
        advertiser.delegate = self
        advertiser.startAdvertisingPeer()
        self.advertiser = advertiser
    }

    func join(code: String) {
        stop()
        self.code = code
        makeSession()
        let browser = MCNearbyServiceBrowser(peer: me, serviceType: Self.service)
        browser.delegate = self
        browser.startBrowsingForPeers()
        self.browser = browser
    }

    func stop() {
        advertiser?.stopAdvertisingPeer()
        advertiser?.delegate = nil
        advertiser = nil
        browser?.stopBrowsingForPeers()
        browser?.delegate = nil
        browser = nil
        lock.lock()
        let old = session
        session = nil
        connected = false
        lock.unlock()
        old?.delegate = nil
        old?.disconnect()
        hostPeer = nil
        retries = 0
        code = ""
    }

    func send(_ message: PeerMessage, reliable: Bool = true) {
        guard let session = currentSession else { return }
        let peers = session.connectedPeers
        guard !peers.isEmpty, let data = try? JSONEncoder().encode(message) else { return }
        try? session.send(data, toPeers: peers, with: reliable ? .reliable : .unreliable)
    }

    // MARK: - Private

    private var currentSession: MCSession? {
        lock.lock()
        defer { lock.unlock() }
        return session
    }

    private var isConnected: Bool {
        get { lock.lock(); defer { lock.unlock() }; return connected }
        set { lock.lock(); connected = newValue; lock.unlock() }
    }

    private func makeSession() {
        let fresh = MCSession(peer: me, securityIdentity: nil, encryptionPreference: .required)
        fresh.delegate = self
        lock.lock()
        session = fresh
        lock.unlock()
    }

    private static func tag(_ code: String) -> String {
        SHA256.hash(data: Data(("tolmach:" + code).utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
    }

    private func invite() {
        guard let browser, let hostPeer, let session = currentSession else { return }
        browser.invitePeer(hostPeer, to: session, withContext: Data(code.utf8), timeout: 30)
    }

    private func report(_ state: LinkState) {
        let handler = onState
        DispatchQueue.main.async {
            MainActor.assumeIsolated { handler?(state) }
        }
    }

    // MARK: - Host

    func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didReceiveInvitationFromPeer peerID: MCPeerID,
                    withContext context: Data?, invitationHandler: @escaping (Bool, MCSession?) -> Void) {
        DispatchQueue.main.async {
            let session = self.currentSession
            // Let in only the phone that read the code, and only one.
            let accepted = session != nil && !self.code.isEmpty && context == Data(self.code.utf8) && !self.isConnected
            invitationHandler(accepted, accepted ? session : nil)
        }
    }

    func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didNotStartAdvertisingPeer error: Error) {
        report(.lost)
    }

    // MARK: - Guest

    func browser(_ browser: MCNearbyServiceBrowser, foundPeer peerID: MCPeerID, withDiscoveryInfo info: [String: String]?) {
        DispatchQueue.main.async {
            guard browser === self.browser, self.hostPeer == nil, info?["t"] == Self.tag(self.code) else { return }
            self.hostPeer = peerID
            self.invite()
        }
    }

    func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID) {}

    func browser(_ browser: MCNearbyServiceBrowser, didNotStartBrowsingForPeers error: Error) {
        report(.lost)
    }

    // MARK: - Session

    func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        DispatchQueue.main.async {
            guard session === self.currentSession else { return }
            switch state {
            case .connected:
                self.isConnected = true
                self.advertiser?.stopAdvertisingPeer()
                self.browser?.stopBrowsingForPeers()
                self.report(.connected)
            case .connecting:
                self.report(.connecting)
            case .notConnected:
                if self.isConnected {
                    self.isConnected = false
                    self.report(.lost)
                } else if self.hostPeer != nil, self.retries < 5 {
                    // The first handshake between two phones sometimes fails: try again.
                    self.retries += 1
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.invite() }
                } else if self.hostPeer != nil {
                    self.report(.lost)
                }
            @unknown default:
                break
            }
        }
    }

    func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
        guard let message = try? JSONDecoder().decode(PeerMessage.self, from: data) else { return }
        let handler = onMessage
        DispatchQueue.main.async {
            MainActor.assumeIsolated { handler?(message) }
        }
    }

    func session(_ session: MCSession, didReceive stream: InputStream, withName streamName: String, fromPeer peerID: MCPeerID) {}

    func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID,
                 with progress: Progress) {}

    func session(_ session: MCSession, didFinishReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID,
                 at localURL: URL?, withError error: Error?) {}
}
