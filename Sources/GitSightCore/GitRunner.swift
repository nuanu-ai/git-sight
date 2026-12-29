import Darwin
import Foundation

struct GitResult {
    let status: Int32
    let standardOutput: Data
    let standardError: String
    /// git had more to print than the caller's limit and was stopped there.
    var isCut = false
}

/// Config for one call. A key is the bytes git compares: a filter's name in it need not be text, and Swift takes
/// two names that look alike for one.
typealias GitConfig = [(key: Data, value: String)]

struct GitRunner {
    /// `config` goes through GIT_CONFIG_KEY_n and GIT_CONFIG_VALUE_n, which take any key as is,
    /// where `-c key=value` would split a key that contains "=". Past `outputLimit` bytes git is stopped, and what
    /// it printed up to there is its answer.
    func run(in repositoryURL: URL, _ arguments: [String], config: GitConfig = [], outputLimit: Int = .max) throws -> GitResult {
        let executable = Self.executable
        // A signed commit would make git log run gpg.program, which the repository's config may point anywhere.
        // Output is read as UTF-8, so git prints messages in it whatever i18n.logOutputEncoding the repository sets.
        let command = [
            executable, "--no-optional-locks", "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null",
            "-c", "log.showSignature=false", "-c", "i18n.logOutputEncoding=UTF-8", "-C", repositoryURL.path
        ] + (Self.takesNamesFromDisk(arguments, in: repositoryURL) ? [] : ["-c", "core.precomposeunicode=false"]) + arguments
        var environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
        // A partial clone would fetch missing objects from the server and write them in; reading fails instead.
        // GIT_NO_LAZY_FETCH needs git 2.45; an empty GIT_ALLOW_PROTOCOL forbids every transport on any git,
        // over any protocol.<name>.allow in the repository's config. Nothing here talks to a server.
        environment.merge(["GIT_OPTIONAL_LOCKS": "0", "GIT_NO_LAZY_FETCH": "1", "GIT_ALLOW_PROTOCOL": "", "LC_ALL": "C", "LANG": "C"]) { _, new in new }
        if !config.isEmpty {
            environment["GIT_CONFIG_COUNT"] = String(config.count)
            for (index, entry) in config.enumerated() { environment["GIT_CONFIG_VALUE_\(index)"] = entry.value }
        }

        func launchError(_ code: Int32) -> NSError {
            let underlying = NSError(domain: NSPOSIXErrorDomain, code: Int(code))
            return NSError(
                domain: "GitSight.GitRunner.ProcessLaunch",
                code: Int(code),
                userInfo: [
                    NSLocalizedDescriptionKey: "git \(arguments.joined(separator: " ")) in \(repositoryURL.path): \(underlying.domain) \(underlying.code): \(underlying.localizedDescription)",
                    NSUnderlyingErrorKey: underlying
                ]
            )
        }

        let outputPipe = try Self.makePipe()
        let errorPipe: (read: Int32, write: Int32)
        do {
            errorPipe = try Self.makePipe()
        } catch {
            close(outputPipe.read)
            close(outputPipe.write)
            throw error
        }

        var fileActions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        posix_spawn_file_actions_init(&fileActions)
        posix_spawnattr_init(&attributes)
        defer {
            posix_spawn_file_actions_destroy(&fileActions)
            posix_spawnattr_destroy(&attributes)
        }
        let setupResults = [
            posix_spawn_file_actions_addclose(&fileActions, outputPipe.read),
            posix_spawn_file_actions_addclose(&fileActions, errorPipe.read),
            posix_spawn_file_actions_adddup2(&fileActions, outputPipe.write, STDOUT_FILENO),
            posix_spawn_file_actions_adddup2(&fileActions, errorPipe.write, STDERR_FILENO),
            posix_spawn_file_actions_addclose(&fileActions, outputPipe.write),
            posix_spawn_file_actions_addclose(&fileActions, errorPipe.write),
            posix_spawnattr_setpgroup(&attributes, 0),
            posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT))
        ]
        if let code = setupResults.first(where: { $0 != 0 }) {
            close(outputPipe.read)
            close(outputPipe.write)
            close(errorPipe.read)
            close(errorPipe.write)
            throw launchError(code)
        }

        let argv = command.map { strdup($0) } + [nil]
        let keys = config.enumerated().map { index, entry in
            (Data("GIT_CONFIG_KEY_\(index)=".utf8) + entry.key + [0]).withUnsafeBytes { strdup($0.baseAddress!.assumingMemoryBound(to: CChar.self)) }
        }
        let envp = environment.map { strdup("\($0.key)=\($0.value)") } + keys + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }
        var pid = pid_t()
        let spawnResult = posix_spawn(&pid, executable, &fileActions, &attributes, argv, envp)
        guard spawnResult == 0 else {
            close(outputPipe.read)
            close(outputPipe.write)
            close(errorPipe.read)
            close(errorPipe.write)
            throw launchError(spawnResult)
        }
        close(outputPipe.write)
        close(errorPipe.write)
        defer {
            close(outputPipe.read)
            close(errorPipe.read)
        }
        guard Self.makeNonblocking(outputPipe.read), Self.makeNonblocking(errorPipe.read) else {
            let code = errno
            Self.terminateAndWait(pid)
            throw launchError(code)
        }

        // The kernel wakes the loop when git writes or exits, so a call returns the moment git ends.
        // Polling with a sleep added up to 10 ms to each of a scan's thousand calls.
        let queue = kqueue()
        guard queue >= 0 else {
            let code = errno
            Self.terminateAndWait(pid)
            throw launchError(code)
        }
        defer { close(queue) }
        var pipes = [Self.event(outputPipe.read, EVFILT_READ, EV_ADD), Self.event(errorPipe.read, EVFILT_READ, EV_ADD)]
        var exit = Self.event(pid, EVFILT_PROC, EV_ADD | EV_ONESHOT, fflags: NOTE_EXIT)
        // A process that exited before this cannot be watched; waitpid below finds it either way.
        guard kevent(queue, &pipes, Int32(pipes.count), nil, 0, nil) == 0 else {
            let code = errno
            Self.terminateAndWait(pid)
            throw launchError(code)
        }
        _ = kevent(queue, &exit, 1, nil, 0, nil)

        var output = Data()
        var errorOutput = Data()
        var status = Int32()
        var didCancel = false
        var didTimeOut = false
        var isCut = false
        let deadline = DispatchTime.now().uptimeNanoseconds + 60 * 1_000_000_000
        var events = Array(repeating: Self.event(0, 0, 0), count: 3)
        // The timeout only paces the cancellation and deadline checks.
        var pace = timespec(tv_sec: 0, tv_nsec: 50_000_000)
        while true {
            let count = kevent(queue, nil, 0, &events, Int32(events.count), &pace)
            if count == -1, errno != EINTR {
                let code = errno
                Self.terminateAndWait(pid)
                throw launchError(code)
            }
            do {
                try Self.readAvailable(outputPipe.read, into: &output)
                try Self.readAvailable(errorPipe.read, into: &errorOutput)
            } catch {
                Self.terminateAndWait(pid)
                throw error
            }
            // A pipe at its end stays readable; unwatched, it cannot wake the loop again and again.
            for event in events.prefix(Int(max(count, 0))) where event.filter == Int16(EVFILT_READ) && event.flags & UInt16(EV_EOF) != 0 {
                var unwatch = Self.event(Int32(event.ident), EVFILT_READ, EV_DELETE)
                _ = kevent(queue, &unwatch, 1, nil, 0, nil)
            }
            if Task.isCancelled {
                didCancel = true
                Self.terminate(pid)
                break
            }
            if DispatchTime.now().uptimeNanoseconds >= deadline {
                didTimeOut = true
                Self.terminate(pid)
                break
            }
            if output.count > outputLimit {
                isCut = true
                Self.terminate(pid)
                break
            }
            let waitResult = waitpid(pid, &status, WNOHANG)
            if waitResult == pid { break }
            if waitResult == -1 {
                if errno == EINTR { continue }
                let code = errno
                Self.terminateAndWait(pid)
                throw launchError(code)
            }
        }
        if didCancel || didTimeOut || isCut { Self.waitForExit(pid, &status) }
        try Self.readAvailable(outputPipe.read, into: &output)
        try Self.readAvailable(errorPipe.read, into: &errorOutput)
        if didCancel { throw CancellationError() }
        if didTimeOut {
            throw NSError(
                domain: "GitSight.GitRunner.Timeout",
                code: Int(ETIMEDOUT),
                userInfo: [NSLocalizedDescriptionKey: "git \(arguments.joined(separator: " ")) in \(repositoryURL.path): stopped after 60 seconds"]
            )
        }
        if output.count > outputLimit { return GitResult(status: 0, standardOutput: output.prefix(outputLimit), standardError: "", isCut: true) }
        return GitResult(
            status: (status & 0x7f) == 0 ? (status >> 8) & 0xff : 128 + (status & 0x7f),
            standardOutput: output,
            standardError: String(decoding: errorOutput, as: UTF8.self)
        )
    }

    /// /usr/bin/git is xcrun's shim: it looks up the developer folder anew on every call, which doubled
    /// the cost of each of a scan's thousand calls. The folder is read once here, where the shim reads it:
    /// DEVELOPER_DIR, else the one xcode-select chose. Anything else still goes through the shim.
    private static let executable: String = {
        let folder = ProcessInfo.processInfo.environment["DEVELOPER_DIR"]
            ?? (try? FileManager.default.destinationOfSymbolicLink(atPath: "/var/db/xcode_select_link"))
        let git = folder.map { $0 + "/usr/bin/git" }
        return git.flatMap { FileManager.default.isExecutableFile(atPath: $0) ? $0 : nil } ?? "/usr/bin/git"
    }()

    private static func event(_ identifier: Int32, _ filter: Int32, _ flags: Int32, fflags: UInt32 = 0) -> kevent {
        kevent(ident: UInt(identifier), filter: Int16(filter), flags: UInt16(flags), fflags: fflags, data: 0, udata: nil)
    }

    private static func makePipe() throws -> (read: Int32, write: Int32) {
        var descriptors = [Int32](repeating: 0, count: 2)
        guard Darwin.pipe(&descriptors) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        return (descriptors[0], descriptors[1])
    }

    private static func makeNonblocking(_ descriptor: Int32) -> Bool {
        let flags = fcntl(descriptor, F_GETFL)
        return flags >= 0 && fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) >= 0
    }

    private static func readAvailable(_ descriptor: Int32, into data: inout Data) throws {
        var buffer = [UInt8](repeating: 0, count: 65_536)
        // Bound each drain so a continuously writing descendant cannot block cancellation.
        for _ in 0..<16 {
            let count = read(descriptor, &buffer, buffer.count)
            if count > 0 {
                data.append(contentsOf: buffer.prefix(count))
                continue
            }
            if count == 0 || errno == EAGAIN || errno == EWOULDBLOCK { return }
            if errno == EINTR { continue }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
    }

    private static func terminate(_ pid: pid_t) {
        if kill(-pid, SIGKILL) != 0 { kill(pid, SIGKILL) }
    }

    private static func waitForExit(_ pid: pid_t, _ status: UnsafeMutablePointer<Int32>) {
        while waitpid(pid, status, 0) == -1 && errno == EINTR {}
    }

    /// Whether a call lists names from the disk, or is given one. For those git on a Mac composes names, an accented
    /// letter into one character, so that both sides match. Every other name here comes from git itself, and composed it
    /// would be another file or branch, or none.
    private static func takesNamesFromDisk(_ arguments: [String], in repositoryURL: URL) -> Bool {
        let words = arguments.prefix { $0 != "--" }
        if ["status", "check-ignore"].contains(words.first) { return true }
        // Branches are files too. APFS keeps their names as git wrote them; HFS+ and others hand them back decomposed.
        guard words.first == "for-each-ref" || words.contains(where: ["--branches", "--remotes", "--tags", "--decorate=full"].contains) else { return false }
        var disk = statfs()
        guard statfs(repositoryURL.path, &disk) == 0 else { return true }
        return withUnsafeBytes(of: disk.f_fstypename) { !$0.starts(with: "apfs\0".utf8) }
    }

    private static func terminateAndWait(_ pid: pid_t) {
        terminate(pid)
        var status = Int32()
        waitForExit(pid, &status)
    }

    func output(in repositoryURL: URL, _ arguments: [String], config: GitConfig = []) throws -> String {
        try output(from: run(in: repositoryURL, arguments, config: config), in: repositoryURL, arguments)
    }

    func data(in repositoryURL: URL, _ arguments: [String]) throws -> Data {
        try checked(run(in: repositoryURL, arguments), in: repositoryURL, arguments)
    }

    func output(from result: GitResult, in repositoryURL: URL, _ arguments: [String]) throws -> String {
        String(decoding: try checked(result, in: repositoryURL, arguments), as: UTF8.self)
    }

    func checked(_ result: GitResult, in repositoryURL: URL, _ arguments: [String]) throws -> Data {
        guard result.status == 0 else {
            let details = result.standardError.trimmingCharacters(in: .whitespacesAndNewlines)
            throw NSError(
                domain: "GitSight.GitRunner.Command",
                code: Int(result.status),
                userInfo: [NSLocalizedDescriptionKey: "git \(arguments.joined(separator: " ")) in \(repositoryURL.path) exited with status \(result.status): \(details.isEmpty ? "no message" : details)"]
            )
        }
        return result.standardOutput
    }

    func optionalOutput(in repositoryURL: URL, _ arguments: [String], expectedStatus: Int32 = 1) throws -> String? {
        let result = try run(in: repositoryURL, arguments)
        if result.status == expectedStatus { return nil }
        return try output(from: result, in: repositoryURL, arguments)
    }
}
