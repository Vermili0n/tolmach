import Foundation

/// Two phones stand side by side and both microphones hear both people. Each phone must
/// recognize only its owner. The rule: the phone that hears the speech louder is the speaker's.
/// The phones tell each other their levels; the quieter one feeds silence to its recognizer.
///
/// Audio is held back a quarter of a second before the decision, so the other phone's level
/// has time to arrive. Thread-safe: `process` runs on the audio thread, the rest on the main one.
final class Arbiter: @unchecked Sendable {
    struct Output {
        var chunks: [[Float]] = []   // audio due for recognition: real or silenced
        var report: Float?           // my level to send to the other phone, when it is time
    }

    private static let quiet: Float = -48   // dB: below it nobody is speaking near this phone
    private static let delay: TimeInterval = 0.25

    private let lock = NSLock()
    private var held: [(due: TimeInterval, samples: [Float])] = []
    private var mine: Float = -90
    private var peer: Float = -90
    private var peerTime: TimeInterval = 0
    private var holding = true          // I had the floor in the last decision
    private var lastReport: TimeInterval = 0
    private var reportedQuiet = true

    private var isHost = false
    private var manualMode = false
    private var talkingNow = false
    private var selfLoudNow = false
    private var peerLoudNow = false

    func reset(isHost: Bool, manual: Bool) {
        lock.lock()
        defer { lock.unlock() }
        held = []
        mine = -90
        peer = -90
        peerTime = 0
        holding = true
        lastReport = 0
        reportedQuiet = true
        self.isHost = isHost
        manualMode = manual
        talkingNow = false
        selfLoudNow = false
        peerLoudNow = false
    }

    /// Manual mode: recognize only while the owner holds the floor with the button.
    var manual: Bool {
        get { lock.lock(); defer { lock.unlock() }; return manualMode }
        set { lock.lock(); manualMode = newValue; lock.unlock() }
    }

    var talking: Bool {
        get { lock.lock(); defer { lock.unlock() }; return talkingNow }
        set { lock.lock(); talkingNow = newValue; lock.unlock() }
    }

    /// A loudspeaker (mine or the other phone's) is reading a translation aloud: nobody listens meanwhile.
    var selfLoud: Bool {
        get { lock.lock(); defer { lock.unlock() }; return selfLoudNow }
        set { lock.lock(); selfLoudNow = newValue; lock.unlock() }
    }

    var peerLoud: Bool {
        get { lock.lock(); defer { lock.unlock() }; return peerLoudNow }
        set { lock.lock(); peerLoudNow = newValue; lock.unlock() }
    }

    func setPeer(level: Float) {
        lock.lock()
        peer = level
        peerTime = ProcessInfo.processInfo.systemUptime
        lock.unlock()
    }

    func process(_ samples: [Float]) -> Output {
        let now = ProcessInfo.processInfo.systemUptime
        var energy: Float = 0
        for sample in samples { energy += sample * sample }
        let level = 10 * log10(energy / Float(max(1, samples.count)) + 1e-9)

        lock.lock()
        defer { lock.unlock() }

        // Smoothed over about a third of a second: single loud clicks do not take the floor.
        mine = mine * 0.7 + level * 0.3
        held.append((now + Self.delay, samples))

        let win: Bool
        if selfLoudNow || peerLoudNow {
            win = false
        } else if manualMode {
            win = talkingNow
        } else if now - peerTime > 0.7 || peer < Self.quiet {
            win = true   // the other phone hears nothing: whatever I hear is mine
        } else {
            // Ties go to the host, and whoever has the floor keeps it unless clearly out-shouted,
            // so the two phones never both win or both lose for long.
            let bias: Float = (isHost ? -1.5 : 1.5) + (holding ? -2 : 2)
            win = mine > peer + bias
        }
        holding = win

        var output = Output()
        while let first = held.first, first.due <= now {
            held.removeFirst()
            output.chunks.append(win ? first.samples : [Float](repeating: 0, count: first.samples.count))
        }

        // Tell the other phone my level up to ten times a second while I hear speech, and once when it stops.
        if now - lastReport >= 0.1 {
            if mine > Self.quiet {
                output.report = mine
                reportedQuiet = false
                lastReport = now
            } else if !reportedQuiet {
                output.report = -90
                reportedQuiet = true
                lastReport = now
            }
        }
        return output
    }
}
