import Foundation

struct TVDevice: Decodable, Identifiable {
    let id: String
    let name: String
    let address: String
    let paired: Bool
}

struct TVApp: Decodable, Identifiable {
    let id: String
    let name: String
}

struct NowPlaying: Decodable {
    let app: String?
    let title: String?
    let detail: String?
    let state: String?
}

struct Reply: Decodable {
    let id: UUID
    let devices: [TVDevice]?
    let apps: [TVApp]?
    let needsPIN: Bool?
    let nowPlaying: NowPlaying?
    let mediaNeedsPairing: Bool?
    let mediaUnavailable: String?
    let error: String?
}

struct DeckError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

@MainActor
final class Bridge {
    private struct Request: Encodable {
        let id: UUID
        let operation: String
        let value: String
    }

    private var process: Process?
    private var input: FileHandle?
    private var output: FileHandle?
    private var generation = UUID()
    private var buffer = Data()
    private var pending: [UUID: CheckedContinuation<Reply, Error>] = [:]

    func request(_ operation: String, _ value: String = "") async throws -> Reply {
        try start()
        guard let input else { throw DeckError(message: "The remote helper is unavailable.") }
        let id = UUID()
        var bytes = try JSONEncoder().encode(Request(id: id, operation: operation, value: value))
        bytes.append(10)
        return try await withCheckedThrowingContinuation { continuation in
            pending[id] = continuation
            do {
                try input.write(contentsOf: bytes)
            } catch {
                stop("The remote helper closed. Scan again to restart it.")
            }
        }
    }

    private func start() throws {
        if let process, process.isRunning { return }
        if process != nil { stop("The remote helper closed. Scan again to restart it.") }

        let bundle = Bundle.main
        guard let script = bundle.url(forResource: "bridge", withExtension: "py"),
              let python = bundle.object(forInfoDictionaryKey: "TVDeckPython") as? String,
              FileManager.default.isExecutableFile(atPath: python) else {
            throw DeckError(message: "Run setup.sh in the TV Deck project folder, then reopen the app.")
        }

        let child = Process()
        let inputPipe = Pipe()
        let outputPipe = Pipe()
        let support = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true
        )
        child.executableURL = URL(fileURLWithPath: python)
        child.arguments = ["-u", script.path, support.appendingPathComponent("TV Deck/pairings.json").path]
        child.standardInput = inputPipe
        child.standardOutput = outputPipe
        child.standardError = FileHandle.standardError
        try child.run()

        let token = UUID()
        generation = token
        process = child
        input = inputPipe.fileHandleForWriting
        output = outputPipe.fileHandleForReading
        let chunks = AsyncStream<Data> { continuation in
            outputPipe.fileHandleForReading.readabilityHandler = { handle in
                let bytes = handle.availableData
                if bytes.isEmpty {
                    handle.readabilityHandler = nil
                    continuation.finish()
                } else {
                    continuation.yield(bytes)
                }
            }
        }
        Task { [weak self] in
            for await bytes in chunks {
                guard let self, self.generation == token else { return }
                self.receive(bytes)
            }
            guard let self, self.generation == token else { return }
            self.stop("The remote helper stopped. Check setup.sh and scan again.")
        }
    }

    private func receive(_ bytes: Data) {
        buffer.append(bytes)
        while let end = buffer.firstIndex(of: 10) {
            let frame = Data(buffer[..<end])
            buffer.removeSubrange(...end)
            guard let reply = try? JSONDecoder().decode(Reply.self, from: frame) else {
                stop("The remote helper returned an invalid response. Scan again.")
                return
            }
            guard let continuation = pending.removeValue(forKey: reply.id) else { continue }
            if let error = reply.error {
                continuation.resume(throwing: DeckError(message: error))
            } else {
                continuation.resume(returning: reply)
            }
        }
    }

    private func stop(_ message: String) {
        generation = UUID()
        output?.readabilityHandler = nil
        try? input?.close()
        if process?.isRunning == true { process?.terminate() }
        process = nil
        input = nil
        output = nil
        buffer.removeAll()
        let outstanding = pending
        pending.removeAll()
        for continuation in outstanding.values {
            continuation.resume(throwing: DeckError(message: message))
        }
    }
}
