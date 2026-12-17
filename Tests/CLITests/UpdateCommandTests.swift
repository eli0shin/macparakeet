import ArgumentParser
import XCTest
@testable import CLI
import MacParakeetCore

private final class FakeUpdateSource: UpdateSource, @unchecked Sendable {
    let latestRelease: Result<LatestRelease, UpdateFailure>
    private let lock = NSLock()
    private var staged: [ReleaseVersion] = []
    private var swapped: [ReleaseVersion] = []

    init(latest: Result<LatestRelease, UpdateFailure>) { latestRelease = latest }

    var stagedVersions: [ReleaseVersion] { lock.withLock { staged } }
    var swappedVersions: [ReleaseVersion] { lock.withLock { swapped } }

    func latest() async -> Result<LatestRelease, UpdateFailure> { latestRelease }
    func staged() async -> ReleaseVersion? { lock.withLock { staged.last } }
    func stage(_ version: ReleaseVersion) async -> Result<Void, UpdateFailure> {
        lock.withLock { staged.append(version) }
        return .success(())
    }
    func swap(_ version: ReleaseVersion) async -> Result<[String], UpdateFailure> {
        lock.withLock { swapped.append(version) }
        return .success(["A note from install.sh."])
    }
    func installedVersion() -> ReleaseVersion? { nil }
    func relaunchAfterExit() throws {}
}

@MainActor
final class UpdateCommandTests: XCTestCase {
    private func version(_ text: String) -> ReleaseVersion { ReleaseVersion(text)! }

    func testUpdateIsRegisteredAndInTheSpec() throws {
        XCTAssertTrue(CLI.configuration.subcommands.contains { $0 == UpdateCommand.self })
        XCTAssertNoThrow(try CLI.parseAsRoot(["update"]))
        XCTAssertThrowsError(try CLI.parseAsRoot(["update", "now"]))
    }

    func testUpdateDownloadsSwapsAndRestartsTheRunningApp() async {
        let source = FakeUpdateSource(latest: .success(LatestRelease(version: version("1.0.1"), ready: true)))
        let controller = UpdateController(source: source, whyNot: "", current: version("1.0.0"))
        var restartedOn: [ReleaseVersion] = []
        let lines = await UpdateCommand.update(controller: controller) { version in
            restartedOn.append(version)
            return "MacParakeet is restarting on \(version)."
        }
        XCTAssertEqual(
            lines,
            .init(
                notes: ["A note from install.sh."],
                result: ["Installed MacParakeet 1.0.1.", "MacParakeet is restarting on 1.0.1."]))
        XCTAssertEqual(source.stagedVersions, [version("1.0.1")])
        XCTAssertEqual(source.swappedVersions, [version("1.0.1")])
        XCTAssertEqual(restartedOn, [version("1.0.1")])
    }

    func testUpdateSaysWhenItIsAlreadyUpToDate() async {
        let source = FakeUpdateSource(latest: .success(LatestRelease(version: version("1.0.0"), ready: true)))
        let controller = UpdateController(source: source, whyNot: "", current: version("1.0.0"))
        let lines = await UpdateCommand.update(controller: controller) { _ in
            XCTFail("an up-to-date update restarts nothing")
            return ""
        }
        XCTAssertEqual(lines, .init(result: ["MacParakeet 1.0.0 is up to date."]))
        XCTAssertEqual(source.swappedVersions, [])
    }

    func testUpdateFailsAndSaysWhyWhenItCantUpdate() async {
        let offline = FakeUpdateSource(latest: .failure(UpdateFailure("no network", offline: true)))
        let lines = await UpdateCommand.update(
            controller: UpdateController(source: offline, whyNot: "", current: version("1.0.0")))
        XCTAssertEqual(lines, .init(failure: "no network"))

        // These tests are a debug build, which never updates
        let debug = await UpdateCommand.update(controller: UpdateController.forRunningBuild())
        XCTAssertEqual(debug, .init(failure: "a debug build doesn't update itself"))
    }

    func testUpdateExitsNonZeroOnFailure() async throws {
        var command = try CLI.parseAsRoot(["update"]) as! UpdateCommand
        do {
            try await command.run()
            XCTFail("a debug build updated")
        } catch let exit as ExitCode {
            XCTAssertEqual(exit, .failure)
        }
    }
}
