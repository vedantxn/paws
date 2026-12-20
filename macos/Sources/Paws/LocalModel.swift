import Foundation

@MainActor
final class LocalModel {
    private let directory = URL.applicationSupportDirectory.appending(path: "Paws/models")
    private var active: Process?
    private var scratch: URL?

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
        init(_ message: String) { self.message = message }
    }

    // Use one offline process per question so the model is released when idle.
    func ask(_ text: String, image: URL?, completion: @escaping @MainActor (Result<String, Error>) -> Void) throws {
        let fm = FileManager.default
        guard active == nil else { throw Failure("Another question is still running.") }
        guard let cli = ["/opt/homebrew/bin/llama-cli", "/usr/local/bin/llama-cli"]
            .first(where: { fm.isExecutableFile(atPath: $0) }) else {
            throw Failure("Paws needs llama-cli. Install llama.cpp with Homebrew and try again.")
        }
        let model = directory.appending(path: "Underdog-Poodle-4B.Q4_K_M.gguf")
        let vision = directory.appending(path: "Underdog-Poodle-4B.mmproj-Q8_0.gguf")
        guard fm.isReadableFile(atPath: model.path) else { throw Failure("Poodle 4B is missing from \(directory.path).") }
        if image != nil && !fm.isReadableFile(atPath: vision.path) {
            throw Failure("Poodle’s vision file is missing from \(directory.path).")
        }
        guard text.utf8.count <= 3000 else { throw Failure("Please shorten the question to fit Poodle’s context window.") }
        let folder = fm.temporaryDirectory.appending(path: "Paws-\(UUID().uuidString)")
        try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let input = folder.appending(path: "question.txt")
        let output = folder.appending(path: "answer.txt")
        let process = Process()
        do {
            try text.write(to: input, atomically: true, encoding: .utf8)
            var args = ["-m", model.path, "--offline", "--single-turn", "--simple-io",
                        "--no-escape", "--no-warmup", "--reasoning", "off",
                        "--system-prompt", "You are Paws, a helpful local Mac assistant. Answer directly and concisely. You can only see attached images and cannot operate the Mac.",
                        "-c", "4096", "-n", "768", "-f", input.path, "-o", output.path]
            if let image { args += ["--mmproj", vision.path, "--image", image.path, "--image-max-tokens", "1024"] }
            process.executableURL = URL(fileURLWithPath: cli)
            process.arguments = args
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            process.terminationHandler = { [weak self] ended in
                Task { @MainActor in
                    defer { try? FileManager.default.removeItem(at: folder) }
                    guard let self, self.active === ended else { return }
                    self.active = nil
                    self.scratch = nil
                    do {
                        guard ended.terminationStatus == 0 else {
                            throw Failure("Poodle stopped before answering. Try a shorter question or a smaller image.")
                        }
                        let transcript = try String(contentsOf: output, encoding: .utf8)
                        let delimiter = "\nAssistant:\n"
                        guard let marker = transcript.range(of: delimiter, options: .backwards) else {
                            throw Failure("Paws couldn’t read the model’s answer.")
                        }
                        let answer = transcript[marker.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !answer.isEmpty else { throw Failure("Poodle returned an empty answer. Please try again.") }
                        completion(.success(answer))
                    } catch { completion(.failure(error)) }
                }
            }
            try process.run()
            active = process
            scratch = folder
        } catch {
            try? fm.removeItem(at: folder)
            throw error
        }
    }

    func stop() {
        if let active, active.isRunning { active.terminate() }
        active = nil
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
        scratch = nil
    }
}
