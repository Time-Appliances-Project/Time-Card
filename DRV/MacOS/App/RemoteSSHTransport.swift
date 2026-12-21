/* SPDX-License-Identifier: BSD-3-Clause */
import Foundation
import Darwin

protocol RemoteBridgeTransport: AnyObject, Sendable {
    func request(_ request: RemoteJSON) throws -> RemoteJSON
    func close()
}

// A single persistent SSH child, never a shell or a listening network service.
// Requests run off the main actor. Cancellation kills only this owned child.
final class RemoteSSHTransport: RemoteBridgeTransport, @unchecked Sendable {
    private let endpoint: RemoteEndpoint
    private let control: Bool
    private let timeout: Double
    private let ioLock = NSLock()
    private let lifecycle = NSLock()
    private var closed = false
    private var child: Process?
    private var input: FileHandle?, output: FileHandle?, errors: FileHandle?
    private var errorBytes = Data()
    // Injectable executable/arguments are for the deterministic transport tests.
    private let executable: String
    private let testArguments: [String]?

    init(endpoint: RemoteEndpoint, control: Bool, timeout: Double = 35,
         executable: String = "/usr/bin/ssh", testArguments: [String]? = nil) throws {
        try endpoint.validate()
        self.endpoint = endpoint; self.control = control; self.timeout = timeout
        self.executable = executable; self.testArguments = testArguments
    }
    deinit { close() }

    private func start() throws {
        lifecycle.lock(); defer { lifecycle.unlock() }
        guard !closed else { throw RemoteConnectionError.transport("Connection closed. Reconnect explicitly.") }
        guard child == nil else { return }
        let process = Process(), stdinPipe = Pipe(), stdoutPipe = Pipe(), stderrPipe = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = try testArguments ?? endpoint.arguments(control: control)
        process.standardInput = stdinPipe; process.standardOutput = stdoutPipe; process.standardError = stderrPipe
        var environment = ProcessInfo.processInfo.environment
        environment["LC_ALL"] = "C"
        process.environment = environment
        try process.run()
        child = process
        input = stdinPipe.fileHandleForWriting; output = stdoutPipe.fileHandleForReading; errors = stderrPipe.fileHandleForReading
        try? stdinPipe.fileHandleForReading.close()
        try? stdoutPipe.fileHandleForWriting.close()
        try? stderrPipe.fileHandleForWriting.close()
        for handle in [input, output, errors].compactMap({ $0 }) {
            let fd = handle.fileDescriptor
            let flags = fcntl(fd, F_GETFL)
            guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else {
                process.terminate()
                throw RemoteConnectionError.transport("Cannot configure bounded SSH pipes.")
            }
        }
        // A broken pipe must be returned as an error, never terminate the GUI.
        if let input { _ = fcntl(input.fileDescriptor, F_SETNOSIGPIPE, 1) }
    }
    private var isClosed: Bool {
        lifecycle.lock(); defer { lifecycle.unlock() }; return closed
    }
    func close() {
        lifecycle.lock()
        guard !closed else { lifecycle.unlock(); return }
        closed = true
        let process = child
        lifecycle.unlock()
        // Abort request polling, then send stdin EOF. The bridge can stop IMU
        // reports and release its lease before SSH exits. Never block the GUI.
        let closeLock = ioLock, closeInput = input
        DispatchQueue.global(qos: .utility).async {
            closeLock.lock(); try? closeInput?.close(); closeLock.unlock()
        }
        if let process {
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 27) {
                if process.isRunning { process.terminate() }
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1) {
                    if process.isRunning { _ = Darwin.kill(process.processIdentifier, SIGKILL) }
                }
            }
        }
    }
    private func drainErrors() {
        guard let errors else { return }
        var bytes = [UInt8](repeating: 0, count: 4096)
        let n = bytes.withUnsafeMutableBytes { Darwin.read(errors.fileDescriptor, $0.baseAddress, $0.count) }
        if n > 0 {
            errorBytes.append(contentsOf: bytes.prefix(n))
            if errorBytes.count > 16_384 { errorBytes.removeFirst(errorBytes.count - 16_384) }
        }
    }
    private var diagnostic: String {
        RemoteJSON.clean(String(decoding: errorBytes, as: UTF8.self)).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    func request(_ request: RemoteJSON) throws -> RemoteJSON {
        ioLock.lock(); defer { ioLock.unlock() }
        do {
            var encoded = try JSONEncoder().encode(request)
            guard encoded.count < 131_072 else { throw RemoteConnectionError.invalid("Request exceeds the bridge's 128 KiB limit.") }
            encoded.append(10)
            try start()
            guard let input, let output, let errors else { throw RemoteConnectionError.transport("SSH pipes unavailable.") }
            let deadline = ProcessInfo.processInfo.systemUptime + timeout
            var sent = 0, received = Data()
            while ProcessInfo.processInfo.systemUptime < deadline {
                guard !isClosed else { throw RemoteConnectionError.transport("Connection closed. An in-flight operation may have an unknown outcome.") }
                var events = [
                    pollfd(fd: output.fileDescriptor, events: Int16(POLLIN), revents: 0),
                    pollfd(fd: errors.fileDescriptor, events: Int16(POLLIN), revents: 0),
                    pollfd(fd: sent < encoded.count ? input.fileDescriptor : -1, events: Int16(POLLOUT), revents: 0),
                ]
                let ready = events.withUnsafeMutableBufferPointer { Darwin.poll($0.baseAddress, nfds_t($0.count), 100) }
                if ready < 0 { if errno == EINTR { continue }; throw RemoteConnectionError.transport("SSH pipe polling failed.") }
                if events[1].revents != 0 { drainErrors() }
                if sent < encoded.count, events[2].revents != 0 {
                    let n = encoded.withUnsafeBytes { Darwin.write(input.fileDescriptor, $0.baseAddress!.advanced(by: sent), $0.count - sent) }
                    if n > 0 { sent += n }
                    else if n < 0 && ![EINTR, EAGAIN, EWOULDBLOCK].contains(errno) {
                        throw RemoteConnectionError.transport("Cannot write to SSH. " + diagnostic)
                    }
                }
                if events[0].revents != 0 {
                    var bytes = [UInt8](repeating: 0, count: 16_384)
                    let n = bytes.withUnsafeMutableBytes { Darwin.read(output.fileDescriptor, $0.baseAddress, $0.count) }
                    if n == 0 {
                        drainErrors()
                        throw RemoteConnectionError.transport("SSH bridge exited. Check key authentication, known hosts, helper installation and signing. " + diagnostic)
                    }
                    if n < 0 {
                        if [EINTR, EAGAIN, EWOULDBLOCK].contains(errno) { continue }
                        throw RemoteConnectionError.transport("SSH response read failed. " + diagnostic)
                    }
                    received.append(contentsOf: bytes.prefix(n))
                    guard received.count <= 2_097_152 else { throw RemoteConnectionError.transport("Remote response exceeds 2 MiB.") }
                    if let newline = received.firstIndex(of: 10) {
                        guard received.index(after: newline) == received.endIndex else {
                            throw RemoteConnectionError.transport("Unexpected extra remote response. Reconnect explicitly.")
                        }
                        let response = try JSONDecoder().decode(RemoteJSON.self, from: received)
                        guard response["protocol"].int == 1, response["ok"].bool != nil else {
                            throw RemoteConnectionError.transport("Unsupported or malformed remote bridge protocol.")
                        }
                        return response
                    }
                }
            }
            throw RemoteConnectionError.transport("SSH request timed out. The operation may have an unknown outcome. No automatic retry. " + diagnostic)
        } catch {
            close()
            throw error
        }
    }
}
