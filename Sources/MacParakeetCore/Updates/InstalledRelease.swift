import Foundation

/// Where updates come from and go to. The real one is `InstalledRelease`; tests use a fake.
public protocol UpdateSource: Sendable {
    func latest() async -> Result<LatestRelease, UpdateFailure>
    /// The newest download staged already, which may be from an earlier run or the CLI
    func staged() async -> ReleaseVersion?
    /// Downloads and checks a version beside the installed app, leaving it alone
    func stage(_ version: ReleaseVersion) async -> Result<Void, UpdateFailure>
    /// Swaps a staged version in for the installed app. Success carries install.sh's notes.
    func swap(_ version: ReleaseVersion) async -> Result<[String], UpdateFailure>
    /// The version of the app updates go to, as it is on disk now
    func installedVersion() -> ReleaseVersion?
    /// Opens the installed app again once this process has ended
    func relaunchAfterExit() throws
}

/// An installed release of MacParakeet: a `MacParakeet.app` built by the release workflow, which
/// carries the `install.sh` it was released with. Its updates go to ~/Applications/MacParakeet.app,
/// where install.sh puts it, wherever the running copy is. docs/distribution.md "Updates".
public struct InstalledRelease: UpdateSource {
    /// The release app's bundle identifier, which install.sh checks
    public static let bundleIdentifier = "com.macparakeet.MacParakeet"
    public static let installerEnvironmentKey = "MACPARAKEET_UPDATE"
    public static let applicationsDirEnvironmentKey = "MACPARAKEET_APPLICATIONS_DIR"

    /// The installer in the running app, which stages and swaps (install.sh's MACPARAKEET_UPDATE)
    public let installer: URL
    /// Where updates go
    public let app: URL
    public let stageDir: URL
    public let version: ReleaseVersion
    let reader: LatestReleaseReader
    let environment: [String: String]

    /// The running app or CLI, when it's part of an installed release; otherwise why it doesn't update itself
    public static func running() -> Result<InstalledRelease, UpdateFailure> {
        #if DEBUG
        let isDebugBuild = true
        #else
        let isDebugBuild = false
        #endif
        let executable = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
        let environment = ProcessInfo.processInfo.environment
        return resolve(
            isDebugBuild: isDebugBuild,
            executable: executable.resolvingSymlinksInPath(),
            environment: environment,
            home: FileManager.default.homeDirectoryForCurrentUser,
            stageDir: URL(fileURLWithPath: AppPaths.appSupportDir).appendingPathComponent("update"),
            readVersion: readVersion(ofApp:),
            isReadable: { FileManager.default.isReadableFile(atPath: $0.path) }
        )
    }

    /// The rules `running()` applies, with the facts given: a debug build, a version that isn't a
    /// release's (`0.0.0`, `dev`), a binary outside a `MacParakeet.app` (`swift run`,
    /// `scripts/dev/run_app.sh`'s MacParakeet-Dev.app) and an app without install.sh (a development
    /// CI artifact) never update.
    static func resolve(
        isDebugBuild: Bool,
        executable: URL,
        environment: [String: String],
        home: URL,
        stageDir: URL,
        readVersion: (URL) -> String?,
        isReadable: (URL) -> Bool
    ) -> Result<InstalledRelease, UpdateFailure> {
        if isDebugBuild { return .failure(UpdateFailure("a debug build doesn't update itself")) }
        let contents = executable.deletingLastPathComponent().deletingLastPathComponent()
        let bundle = contents.deletingLastPathComponent()
        guard executable.deletingLastPathComponent().lastPathComponent == "MacOS",
            contents.lastPathComponent == "Contents",
            bundle.lastPathComponent == "MacParakeet.app"
        else {
            return .failure(
                UpdateFailure(
                    "\(executable.path) isn't in an installed MacParakeet.app, so it doesn't update itself"))
        }
        let versionText = readVersion(bundle) ?? "unknown"
        guard let version = ReleaseVersion(versionText), version != ReleaseVersion("0.0.0") else {
            return .failure(UpdateFailure("MacParakeet \(versionText) isn't a release, so it doesn't update itself"))
        }
        let installer = contents.appendingPathComponent("Resources/install.sh")
        guard isReadable(installer) else {
            return .failure(
                UpdateFailure(
                    "this MacParakeet \(version) isn't a GitHub release build (it has no install.sh), so it doesn't update itself"
                ))
        }
        let applications =
            environment[applicationsDirEnvironmentKey].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
            ?? home.appendingPathComponent("Applications")
        return .success(
            InstalledRelease(
                installer: installer,
                app: applications.appendingPathComponent("MacParakeet.app"),
                stageDir: stageDir,
                version: version,
                reader: .live(environment: environment, userAgent: "MacParakeet/\(version)"),
                environment: environment
            ))
    }

    /// The app's `CFBundleShortVersionString`, read from disk each time (Bundle caches it)
    static func readVersion(ofApp app: URL) -> String? {
        guard let data = try? Data(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
            let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return nil }
        return plist["CFBundleShortVersionString"] as? String
    }

    public func latest() async -> Result<LatestRelease, UpdateFailure> { await reader.latest() }

    public func staged() async -> ReleaseVersion? {
        let dirs = (try? FileManager.default.contentsOfDirectory(atPath: stageDir.path)) ?? []
        return
            dirs
            .filter {
                FileManager.default.isExecutableFile(
                    atPath: stageDir.appendingPathComponent("\($0)/MacParakeet.app/Contents/MacOS/MacParakeet").path)
            }
            .compactMap { ReleaseVersion($0) }
            .max()
    }

    public func stage(_ version: ReleaseVersion) async -> Result<Void, UpdateFailure> {
        await runInstaller("stage", version).map { _ in () }
    }

    public func swap(_ version: ReleaseVersion) async -> Result<[String], UpdateFailure> {
        await runInstaller("swap", version)
    }

    public func installedVersion() -> ReleaseVersion? {
        Self.readVersion(ofApp: app).flatMap(ReleaseVersion.init)
    }

    /// The installer is read from the running app before it runs, since a swap replaces that app
    private func runInstaller(_ mode: String, _ version: ReleaseVersion) async -> Result<[String], UpdateFailure> {
        guard let script = try? String(contentsOf: installer, encoding: .utf8) else {
            return .failure(UpdateFailure("can't read \(installer.path)"))
        }
        var environment = environment
        environment[Self.installerEnvironmentKey] = mode
        environment["MACPARAKEET_VERSION"] = version.description
        environment["MACPARAKEET_STAGE_DIR"] = stageDir.path
        environment[Self.applicationsDirEnvironmentKey] = app.deletingLastPathComponent().path
        let output: UpdateProcessOutput
        do {
            output = try await UpdateProcess.run(
                URL(fileURLWithPath: "/bin/bash"), ["-c", script, "install.sh"],
                environment: environment, timeout: 30 * 60)
        } catch {
            return .failure(UpdateFailure("can't run the installer: \(error.localizedDescription)"))
        }
        let lines = output.stderr.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return output.status == 0
            ? .success(lines)
            : .failure(UpdateFailure(lines.last ?? "the installer failed (exit code \(output.status))"))
    }

    public func relaunchAfterExit() throws {
        // `open`, so launchd starts it as it does from the Dock and macOS checks its permissions
        // against MacParakeet itself, not this script.
        let script = """
            pid=$1
            i=0; while kill -0 "$pid" 2>/dev/null && [ $i -lt 600 ]; do sleep 0.1; i=$((i + 1)); done
            exec /usr/bin/open "$0"
            """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script, app.path, String(ProcessInfo.processInfo.processIdentifier)]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
    }
}
