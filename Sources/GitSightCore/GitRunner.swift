import Foundation

struct GitRunner {
    /// `config` goes through GIT_CONFIG_KEY_n and GIT_CONFIG_VALUE_n, which take any key as is,
    /// where `-c key=value` would split a key that contains "=".
    func run(in repositoryURL: URL, _ arguments: [String], config: [(key: String, value: String)] = []) throws -> ProcessResult {
        // A signed commit would make git log run gpg.program, which the repository's config may point anywhere.
        let command = [
            "--no-optional-locks", "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null",
            "-c", "log.showSignature=false", "-C", repositoryURL.path
        ] + arguments
        var environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
        // A partial clone would fetch missing objects from the server and write them in; reading fails instead.
        environment.merge(["GIT_OPTIONAL_LOCKS": "0", "GIT_NO_LAZY_FETCH": "1", "LC_ALL": "C", "LANG": "C"]) { _, new in new }
        if !config.isEmpty {
            environment["GIT_CONFIG_COUNT"] = String(config.count)
            for (index, entry) in config.enumerated() {
                environment["GIT_CONFIG_KEY_\(index)"] = entry.key
                environment["GIT_CONFIG_VALUE_\(index)"] = entry.value
            }
        }
        return try ProcessRunner(
            executable: Self.executable,
            arguments: command,
            environment: environment,
            timeoutSeconds: 60,
            label: "git \(arguments.joined(separator: " ")) in \(repositoryURL.path)",
            errorDomain: "GitSight.GitRunner"
        ).run()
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

    func output(in repositoryURL: URL, _ arguments: [String], config: [(key: String, value: String)] = []) throws -> String {
        try output(from: run(in: repositoryURL, arguments, config: config), in: repositoryURL, arguments)
    }

    func data(in repositoryURL: URL, _ arguments: [String]) throws -> Data {
        try checked(run(in: repositoryURL, arguments), in: repositoryURL, arguments)
    }

    func output(from result: ProcessResult, in repositoryURL: URL, _ arguments: [String]) throws -> String {
        String(decoding: try checked(result, in: repositoryURL, arguments), as: UTF8.self)
    }

    private func checked(_ result: ProcessResult, in repositoryURL: URL, _ arguments: [String]) throws -> Data {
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
