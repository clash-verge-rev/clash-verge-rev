import Foundation

/// Owns the mihomo child process and its lifecycle.
public final class CoreManager: @unchecked Sendable {
    public typealias LogHandler = @Sendable (CoreLogMessage) -> Void
    public typealias StateHandler = @Sendable (CoreRunState) -> Void

    private let queue = DispatchQueue(label: "io.github.clash-verge-rev.core-manager")
    private var process: Process?
    private var stdoutPipe: Pipe?
    private var stderrPipe: Pipe?
    private var outputTail: [String] = []
    private var state: CoreRunState = .stopped
    private var intentionalStop = false
    private var executableURL: URL?
    private var stderrBuffer = Data()
    private var stdoutBuffer = Data()

    public var onLog: LogHandler?
    public var onStateChange: StateHandler?

    public init() {}

    public var currentState: CoreRunState {
        queue.sync { state }
    }

    public var currentPID: Int32? {
        queue.sync { process?.isRunning == true ? process?.processIdentifier : nil }
    }

    public var currentExecutable: URL? {
        queue.sync { executableURL }
    }

    public var recentOutput: [String] {
        queue.sync { outputTail }
    }

    public func start(executable: URL, configuration: URL, home: URL, extraArguments: [String] = []) throws {
        try queue.sync {
            if let process, process.isRunning {
                throw AppError("Mihomo core is already running.")
            }
            guard FileManager.default.isExecutableFile(atPath: executable.path) else {
                throw AppError("Mihomo core was not found at \(executable.path). Install Homebrew mihomo or place verge-mihomo in the app bundle.")
            }
            intentionalStop = false
            outputTail.removeAll()
            stderrBuffer.removeAll()
            stdoutBuffer.removeAll()
            executableURL = executable
            let task = Process()
            task.executableURL = executable
            task.arguments = ["-d", home.path, "-f", configuration.path] + extraArguments
            task.currentDirectoryURL = home
            var environment = ProcessInfo.processInfo.environment
            let extraPaths = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
            environment["PATH"] = (environment["PATH"].map { "\($0):\(extraPaths)" }) ?? extraPaths
            task.environment = environment

            let outPipe = Pipe()
            let errPipe = Pipe()
            task.standardOutput = outPipe
            task.standardError = errPipe
            task.standardInput = FileHandle.nullDevice

            outPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let data = handle.availableData
                guard !data.isEmpty else { return }
                self?.consume(data: data, isError: false)
            }
            errPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let data = handle.availableData
                guard !data.isEmpty else { return }
                self?.consume(data: data, isError: true)
            }
            task.terminationHandler = { [weak self] finished in
                guard let self else { return }
                self.queue.async {
                    outPipe.fileHandleForReading.readabilityHandler = nil
                    errPipe.fileHandleForReading.readabilityHandler = nil
                    guard self.process === finished else { return }
                    self.process = nil
                    self.stdoutPipe = nil
                    self.stderrPipe = nil
                    if self.intentionalStop {
                        self.updateState(.stopped)
                    } else {
                        let tail = self.outputTail.suffix(6).joined(separator: "\n")
                        let reason = finished.terminationReason == .uncaughtSignal
                            ? "Core exited after signal \(finished.terminationStatus)"
                            : "Core exited with status \(finished.terminationStatus)"
                        let message = tail.isEmpty ? reason : "\(reason)\n\(tail)"
                        self.updateState(.failed(message))
                    }
                }
            }

            self.process = task
            self.stdoutPipe = outPipe
            self.stderrPipe = errPipe
            self.updateState(.starting)
            do {
                try task.run()
            } catch {
                self.process = nil
                self.stdoutPipe = nil
                self.stderrPipe = nil
                let failure = CoreRunState.failed("Failed to launch mihomo: \(error.localizedDescription)")
                self.updateState(failure)
                throw AppError("Failed to launch mihomo: \(error.localizedDescription)")
            }
            self.updateState(.running)
        }
    }

    private func consume(data: Data, isError: Bool) {
        queue.async { [weak self] in
            guard let self else { return }
            var buffer = isError ? self.stderrBuffer : self.stdoutBuffer
            buffer.append(data)
            while let newline = buffer.firstIndex(of: 0x0A) {
                let lineData = buffer.subdata(in: buffer.startIndex..<newline)
                buffer.removeSubrange(buffer.startIndex...newline)
                if var line = String(data: lineData, encoding: .utf8) {
                    line = line.trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
                    if line.isEmpty { continue }
                    self.recordOutput(line, isError: isError)
                }
            }
            if buffer.count > 64 * 1024 {
                buffer.removeFirst(buffer.count - 32 * 1024)
            }
            if isError { self.stderrBuffer = buffer } else { self.stdoutBuffer = buffer }
        }
    }

    private func recordOutput(_ line: String, isError: Bool) {
        outputTail.append(line)
        if outputTail.count > 80 { outputTail.removeFirst(outputTail.count - 80) }
        let lower = line.lowercased()
        let level: String
        if lower.contains("level=error") || lower.contains("level=fatal") || lower.contains(" panic") || isError && lower.contains("error") {
            level = "error"
        } else if lower.contains("level=warn") {
            level = "warning"
        } else if lower.contains("level=debug") {
            level = "debug"
        } else if lower.contains("level=trace") {
            level = "trace"
        } else {
            level = isError ? "error" : "info"
        }
        onLog?(CoreLogMessage(level: level, payload: line))
    }

    private func updateState(_ newState: CoreRunState) {
        state = newState
        onStateChange?(newState)
    }

    public func stop(timeout: TimeInterval = 4) async {
        let running: Process? = queue.sync {
            intentionalStop = true
            return process
        }
        guard let running, running.isRunning else {
            queue.sync {
                if self.process == nil || self.process === running {
                    self.process = nil
                    self.stdoutPipe = nil
                    self.stderrPipe = nil
                    if case .stopped = state {} else { updateState(.stopped) }
                }
            }
            return
        }
        queue.sync {
            if self.process === running { updateState(.stopping) }
        }
        running.terminate()
        let deadline = Date().addingTimeInterval(timeout)
        while running.isRunning && Date() < deadline {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        if running.isRunning {
            kill(running.processIdentifier, SIGKILL)
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
        queue.sync {
            if self.process === running {
                self.process = nil
                self.stdoutPipe = nil
                self.stderrPipe = nil
                self.updateState(.stopped)
            } else if self.process == nil {
                if case .stopped = state {} else { self.updateState(.stopped) }
            }
            // A newer process was installed while the old one was stopping; leave its state alone.
        }
    }

    public func restart(executable: URL, configuration: URL, home: URL) async throws {
        await stop()
        try start(executable: executable, configuration: configuration, home: home)
    }

    public func forceStopSynchronously() {
        queue.sync {
            intentionalStop = true
            if let process, process.isRunning {
                process.terminate()
                let deadline = Date().addingTimeInterval(2)
                while process.isRunning && Date() < deadline {
                    usleep(50_000)
                }
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
            process = nil
            if case .stopped = state {} else { updateState(.stopped) }
        }
    }
}
