import Foundation

/// Thin Swift layer over the TinyASR C API (include/tinyasr.h).
/// Audio in: mono Float32, 16 kHz, [-1, 1]. One language per session.

struct ASRError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

struct ASRWord: Decodable, Sendable {
    let text: String
    let join: Bool?

    static func render(_ words: [ASRWord]) -> String {
        var out = ""
        for word in words {
            if !out.isEmpty && word.join != true { out += " " }
            out += word.text
        }
        return out
    }
}

/// "commit": final words (append). "partial": open + tail, not final yet.
/// "eou": end of turn at a pause, p > 0.5 means the sentence is over.
struct ASREvent: Decodable, Sendable {
    let type: String
    let words: [ASRWord]?
    let open: [ASRWord]?
    let tail: [ASRWord]?
    let p: Double?
}

final class ASRModel: @unchecked Sendable {
    fileprivate let handle: OpaquePointer

    /// Paths of the uncompressed .tzf pack and silero_vad.onnx. Blocking: call off the main thread.
    init(asrPath: String, vadPath: String) throws {
        var err = [CChar](repeating: 0, count: 1024)
        guard let pointer = tinyasr_load_file(asrPath, vadPath, &err, err.count) else {
            throw ASRError(message: String(cString: err))
        }
        // The header's advice for Apple devices: as many threads as there are performance cores.
        var cores: Int32 = 0
        var size = MemoryLayout<Int32>.size
        if sysctlbyname("hw.perflevel0.physicalcpu", &cores, &size, nil, 0) != 0 { cores = 2 }
        tinyasr_set_threads(pointer, UInt32(max(1, min(Int(cores), 4))))
        handle = pointer
    }

    deinit { tinyasr_free(handle) }

    var languages: [String] {
        (0..<tinyasr_lang_count(handle)).compactMap { index in
            tinyasr_lang(handle, index).map { String(cString: $0) }
        }
    }
}

/// A live recognition. Not thread-safe: use from one serial queue. Keeps its model alive.
final class ASRSession {
    private let model: ASRModel
    private let handle: OpaquePointer
    private var finished = false

    init(model: ASRModel, language: String) throws {
        var err = [CChar](repeating: 0, count: 1024)
        // clock: nil, beam: 0 (the library default), low_cpu: 0
        guard let pointer = tinyasr_session_new(model.handle, language, nil, 0, 0, &err, err.count) else {
            throw ASRError(message: String(cString: err))
        }
        self.model = model
        handle = pointer
    }

    deinit { tinyasr_session_free(handle) }

    func push(_ samples: [Float]) throws -> [ASREvent] {
        guard !finished, !samples.isEmpty else { return [] }
        return try samples.withUnsafeBufferPointer { buffer in
            try Self.decode(tinyasr_session_push(handle, buffer.baseAddress, buffer.count))
        }
    }

    func finish() throws -> [ASREvent] {
        guard !finished else { return [] }
        finished = true
        return try Self.decode(tinyasr_session_finish(handle))
    }

    // The returned JSON lives in the session until its next call: decode it right away.
    private static func decode(_ pointer: UnsafePointer<CChar>?) throws -> [ASREvent] {
        guard let pointer else { return [] }
        let data = Data(String(cString: pointer).utf8)
        if data.isEmpty { return [] }
        return try JSONDecoder().decode([ASREvent].self, from: data)
    }
}
