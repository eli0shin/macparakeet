import Foundation
import XCTest
@testable import MacParakeetCore

private func v(_ text: String) -> ReleaseVersion { ReleaseVersion(text)! }

private func releaseJSON(_ tag: String, assets: [String]) -> Data {
    let json: [String: Any] = ["tag_name": tag, "assets": assets.map { ["name": $0] }]
    return try! JSONSerialization.data(withJSONObject: json)
}

private func latest(_ version: String, ready: Bool = true) -> Result<LatestRelease, UpdateFailure> {
    .success(LatestRelease(version: v(version), ready: ready))
}

private let offline: Result<LatestRelease, UpdateFailure> = .failure(UpdateFailure("no network", offline: true))

private final class FakeSource: UpdateSource, @unchecked Sendable {
    private let lock = NSLock()
    private var _latest: Result<LatestRelease, UpdateFailure>
    private var _staged: ReleaseVersion?
    private var _installed: ReleaseVersion?
    private var _stageFails = false
    private var _swapFails = false
    private var _stagedCalls: [ReleaseVersion] = []
    private var _swapped: [ReleaseVersion] = []
    private var _relaunches = 0

    init(latest: Result<LatestRelease, UpdateFailure>, staged: ReleaseVersion? = nil, installed: ReleaseVersion? = nil)
    {
        _latest = latest
        _staged = staged
        _installed = installed
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    func set(latest: Result<LatestRelease, UpdateFailure>) { locked { _latest = latest } }
    func set(stageFails: Bool) { locked { _stageFails = stageFails } }
    func set(swapFails: Bool) { locked { _swapFails = swapFails } }
    func set(installed: ReleaseVersion?) { locked { _installed = installed } }
    var stagedCalls: [ReleaseVersion] { locked { _stagedCalls } }
    var swapped: [ReleaseVersion] { locked { _swapped } }
    var relaunches: Int { locked { _relaunches } }

    func latest() async -> Result<LatestRelease, UpdateFailure> { locked { _latest } }
    func staged() async -> ReleaseVersion? { locked { _staged } }
    func stage(_ version: ReleaseVersion) async -> Result<Void, UpdateFailure> {
        locked {
            _stagedCalls.append(version)
            if _stageFails { return .failure(UpdateFailure("the download broke")) }
            _staged = version
            return .success(())
        }
    }
    func swap(_ version: ReleaseVersion) async -> Result<[String], UpdateFailure> {
        locked {
            if _swapFails { return .failure(UpdateFailure("the swap broke")) }
            _swapped.append(version)
            _staged = nil
            _installed = version
            return .success([])
        }
    }
    func installedVersion() -> ReleaseVersion? { locked { _installed } }
    func relaunchAfterExit() throws { locked { _relaunches += 1 } }
}

final class ReleaseVersionAndPlanTests: XCTestCase {
    func testVersionsCompareByNumber() {
        XCTAssertGreaterThan(v("1.0.10"), v("1.0.9"))
        XCTAssertGreaterThan(v("2.0.0"), v("1.99.99"))
        XCTAssertEqual(v("v1.0.4"), v("1.0.4"))
        XCTAssertEqual(v("v1.0.4").description, "1.0.4")
        for bad in [
            "", "v", "1.0", "1.0.4.5", "1.0.x", "1..0", "1.0.4-rc.1", "-1.0.0", "+1.0.0", "1.0.+4", "dev", "1.0.٣",
        ] {
            XCTAssertNil(ReleaseVersion(bad), bad)
        }
    }

    func testAReleaseIsReadyOnceItsDiskImageAndChecksumAreUp() {
        let both = ["MacParakeet.dmg", "MacParakeet.dmg.sha256"]
        XCTAssertEqual(
            LatestRelease.parse(releaseJSON("v1.2.3", assets: both)),
            .success(LatestRelease(version: v("1.2.3"), ready: true)))
        XCTAssertEqual(
            LatestRelease.parse(releaseJSON("v1.2.3", assets: [both[0]])),
            .success(LatestRelease(version: v("1.2.3"), ready: false)))
        XCTAssertEqual(
            LatestRelease.parse(releaseJSON("v1.2.3", assets: [])),
            .success(LatestRelease(version: v("1.2.3"), ready: false)))
        XCTAssertEqual(
            LatestRelease.parse(releaseJSON("nightly", assets: both)),
            .failure(UpdateFailure("the release's tag 'nightly' isn't a version")))
        XCTAssertEqual(LatestRelease.parse(Data("{}".utf8)), .failure(UpdateFailure("GitHub's answer has no tag_name")))
        XCTAssertEqual(
            LatestRelease.parse(Data("<html>".utf8)), .failure(UpdateFailure("GitHub's answer isn't a release")))
    }

    func testARestartToUpdateInstallsTheLatestReleaseOrWhatIsDownloadedAlready() {
        let current = v("1.0.0")
        XCTAssertEqual(updatePlan(current: current, latest: latest("1.0.0"), ready: nil), .upToDate)
        XCTAssertEqual(updatePlan(current: current, latest: latest("0.9.0"), ready: nil), .upToDate)
        XCTAssertEqual(updatePlan(current: current, latest: latest("1.0.1"), ready: nil), .download(v("1.0.1")))
        XCTAssertEqual(
            updatePlan(current: current, latest: latest("1.0.1"), ready: v("1.0.1")), .install(v("1.0.1"), note: nil))
        XCTAssertEqual(updatePlan(current: current, latest: latest("1.0.2"), ready: v("1.0.1")), .download(v("1.0.2")))
        XCTAssertEqual(
            updatePlan(current: current, latest: latest("1.0.2", ready: false), ready: v("1.0.1")),
            .install(
                v("1.0.1"),
                note:
                    "MacParakeet 1.0.2 is out, but its download isn't up yet; installing the 1.0.1 downloaded already.")
        )
        XCTAssertEqual(
            updatePlan(current: current, latest: latest("1.0.2", ready: false), ready: nil),
            .fail("MacParakeet 1.0.2 is out, but its download isn't up yet; try again in a few minutes"))
        XCTAssertEqual(
            updatePlan(current: current, latest: offline, ready: v("1.0.1")),
            .install(v("1.0.1"), note: "Can't check for updates (no network); installing the 1.0.1 downloaded already.")
        )
        XCTAssertEqual(updatePlan(current: current, latest: offline, ready: nil), .fail("no network"))
        // A download that isn't newer than what runs is never installed
        XCTAssertEqual(updatePlan(current: current, latest: offline, ready: v("1.0.0")), .fail("no network"))
    }

    func testACheckIsDueHourlyAfterWakingAndAtEveryLookWithoutNetwork() {
        func elapsed(_ continuous: Int64, _ suspending: Int64) -> UpdateElapsed {
            UpdateElapsed(continuous: .seconds(continuous), suspending: .seconds(suspending))
        }
        let hour = UpdateController.checkEvery
        XCTAssertEqual(hour, .seconds(3600))
        XCTAssertFalse(
            updateCheckDue(every: hour, sinceCheck: elapsed(1800, 1800), sinceLook: elapsed(30, 30), offline: false))
        XCTAssertTrue(
            updateCheckDue(every: hour, sinceCheck: elapsed(3600, 3600), sinceLook: elapsed(30, 30), offline: false))
        XCTAssertTrue(
            updateCheckDue(every: hour, sinceCheck: elapsed(30, 30), sinceLook: elapsed(30, 30), offline: true))
        // Asleep for 20 minutes since the last look: due, though the hour isn't up
        XCTAssertTrue(
            updateCheckDue(every: hour, sinceCheck: elapsed(1300, 100), sinceLook: elapsed(1230, 30), offline: false))
        // A look that came a little late isn't a sleep
        XCTAssertFalse(
            updateCheckDue(every: hour, sinceCheck: elapsed(100, 99), sinceLook: elapsed(31, 30), offline: false))
    }
}

final class LatestReleaseReaderTests: XCTestCase {
    private actor Requests {
        var made: [(url: String, token: String?)] = []
        func record(_ url: URL, _ token: String?) { made.append((url.absoluteString, token)) }
    }

    private func reader(
        _ url: String,
        token: String?,
        answers: [Result<Data, ReleaseRequestFailure>],
        requests: Requests
    ) -> LatestReleaseReader {
        let answers = OSAllocatedAnswers(answers)
        return LatestReleaseReader(
            releaseURL: url,
            token: { token },
            request: { url, token in
                await requests.record(url, token)
                return answers.next()
            })
    }

    private let release = releaseJSON("v2.0.0", assets: ["MacParakeet.dmg", "MacParakeet.dmg.sha256"])

    func testTheGitHubCLIsTokenGoesOnlyToGitHubsAPI() async {
        let requests = Requests()
        let api = reader(
            LatestReleaseReader.defaultReleaseURL, token: "gho_abc", answers: [.success(release)], requests: requests)
        let result = await api.latest()
        XCTAssertEqual(result, .success(LatestRelease(version: v("2.0.0"), ready: true)))
        let made = await requests.made
        XCTAssertEqual(made.map(\.token), ["gho_abc"])

        let elsewhere = Requests()
        let file = reader(
            "file:///tmp/latest.json", token: "gho_abc", answers: [.success(release)], requests: elsewhere)
        _ = await file.latest()
        let madeElsewhere = await elsewhere.made
        XCTAssertEqual(madeElsewhere.map(\.token), [nil])
    }

    func testARefusedTokenIsDroppedAndTheRequestMadeOnceMoreWithoutIt() async {
        let requests = Requests()
        let api = reader(
            LatestReleaseReader.defaultReleaseURL, token: "gho_revoked",
            answers: [.failure(ReleaseRequestFailure(why: "GitHub answered 401", httpStatus: 401)), .success(release)],
            requests: requests)
        let result = await api.latest()
        XCTAssertEqual(result, .success(LatestRelease(version: v("2.0.0"), ready: true)))
        let made = await requests.made
        XCTAssertEqual(made.map(\.token), ["gho_revoked", nil])
    }

    func testNoNetworkIsNotRetriedAndSaysItWasOffline() async {
        let requests = Requests()
        let api = reader(
            LatestReleaseReader.defaultReleaseURL, token: "gho_abc",
            answers: [
                .failure(ReleaseRequestFailure(why: "The Internet connection appears to be offline.", offline: true))
            ],
            requests: requests)
        let result = await api.latest()
        XCTAssertEqual(
            result,
            .failure(
                UpdateFailure(
                    "can't read the latest release from \(LatestReleaseReader.defaultReleaseURL): The Internet connection appears to be offline.",
                    offline: true)))
        let made = await requests.made
        XCTAssertEqual(made.count, 1)
    }

    func testWithoutATokenTheRequestGoesUnauthenticated() async {
        let requests = Requests()
        let api = reader(
            LatestReleaseReader.defaultReleaseURL, token: nil, answers: [.success(release)], requests: requests)
        _ = await api.latest()
        let made = await requests.made
        XCTAssertEqual(made.map(\.token), [nil])
    }

    func testTheReleaseURLCanPointElsewhere() {
        let reader = LatestReleaseReader.live(
            environment: ["MACPARAKEET_RELEASE_URL": "file:///tmp/x.json"], userAgent: "t")
        XCTAssertEqual(reader.releaseURL, "file:///tmp/x.json")
        XCTAssertEqual(
            LatestReleaseReader.live(environment: [:], userAgent: "t").releaseURL, LatestReleaseReader.defaultReleaseURL
        )
    }

    func testOnlyOneWordOfPrintableASCIIIsAToken() {
        XCTAssertEqual(GitHubToken.sanitized("gho_abc123\n"), "gho_abc123")
        XCTAssertNil(GitHubToken.sanitized(""))
        XCTAssertNil(GitHubToken.sanitized("\n"))
        XCTAssertNil(GitHubToken.sanitized("two words"))
        XCTAssertNil(GitHubToken.sanitized("tok\u{7}en"))
        XCTAssertNil(GitHubToken.sanitized("tokén"))
    }
}

/// Hands out canned answers in order, from any thread
private final class OSAllocatedAnswers: @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [Result<Data, ReleaseRequestFailure>]

    init(_ answers: [Result<Data, ReleaseRequestFailure>]) { self.answers = answers }

    func next() -> Result<Data, ReleaseRequestFailure> {
        lock.lock()
        defer { lock.unlock() }
        return answers.isEmpty ? .failure(ReleaseRequestFailure(why: "no more answers")) : answers.removeFirst()
    }
}

final class InstalledReleaseTests: XCTestCase {
    private let app = URL(fileURLWithPath: "/Users/me/Applications/MacParakeet.app")
    private let stageDir = URL(fileURLWithPath: "/tmp/stage")

    private func resolve(
        debug: Bool = false,
        executable: String = "/Users/me/Applications/MacParakeet.app/Contents/MacOS/MacParakeet",
        version: String? = "1.2.3",
        hasInstaller: Bool = true,
        environment: [String: String] = [:]
    ) -> Result<InstalledRelease, UpdateFailure> {
        InstalledRelease.resolve(
            isDebugBuild: debug,
            executable: URL(fileURLWithPath: executable),
            environment: environment,
            home: URL(fileURLWithPath: "/Users/me"),
            stageDir: stageDir,
            readVersion: { _ in version },
            isReadable: { $0.lastPathComponent == "install.sh" && hasInstaller })
    }

    private func why(_ result: Result<InstalledRelease, UpdateFailure>) -> String? {
        if case .failure(let failure) = result { return failure.why }
        return nil
    }

    func testAnInstalledReleaseUpdatesItselfAndItsCLI() throws {
        let release = try resolve().get()
        XCTAssertEqual(release.version, v("1.2.3"))
        XCTAssertEqual(release.installer.path, "/Users/me/Applications/MacParakeet.app/Contents/Resources/install.sh")
        XCTAssertEqual(release.app.path, "/Users/me/Applications/MacParakeet.app")
        XCTAssertEqual(release.stageDir, stageDir)

        let cli = try resolve(executable: "/Users/me/Applications/MacParakeet.app/Contents/MacOS/macparakeet-cli").get()
        XCTAssertEqual(cli.version, v("1.2.3"))

        // A copy elsewhere, /Applications included, updates where install.sh puts MacParakeet
        let elsewhere = try resolve(executable: "/Users/me/Downloads/MacParakeet.app/Contents/MacOS/MacParakeet").get()
        XCTAssertEqual(elsewhere.app.path, "/Users/me/Applications/MacParakeet.app")
        XCTAssertEqual(elsewhere.installer.path, "/Users/me/Downloads/MacParakeet.app/Contents/Resources/install.sh")
        let systemWide = try resolve(executable: "/Applications/MacParakeet.app/Contents/MacOS/MacParakeet").get()
        XCTAssertEqual(systemWide.app.path, "/Users/me/Applications/MacParakeet.app")
        XCTAssertEqual(systemWide.installer.path, "/Applications/MacParakeet.app/Contents/Resources/install.sh")

        let tests = try resolve(environment: ["MACPARAKEET_APPLICATIONS_DIR": "/tmp/apps"]).get()
        XCTAssertEqual(tests.app.path, "/tmp/apps/MacParakeet.app")
    }

    func testOnlyInstalledReleasesUpdate() {
        XCTAssertEqual(why(resolve(debug: true)), "a debug build doesn't update itself")
        XCTAssertEqual(why(resolve(version: "0.0.0")), "MacParakeet 0.0.0 isn't a release, so it doesn't update itself")
        XCTAssertEqual(why(resolve(version: "dev")), "MacParakeet dev isn't a release, so it doesn't update itself")
        XCTAssertEqual(why(resolve(version: nil)), "MacParakeet unknown isn't a release, so it doesn't update itself")
        XCTAssertEqual(
            why(resolve(executable: "/repo/.build/debug/macparakeet-cli")),
            "/repo/.build/debug/macparakeet-cli isn't in an installed MacParakeet.app, so it doesn't update itself")
        XCTAssertEqual(
            why(resolve(executable: "/repo/dist/MacParakeet-Dev.app/Contents/MacOS/MacParakeet")),
            "/repo/dist/MacParakeet-Dev.app/Contents/MacOS/MacParakeet isn't in an installed MacParakeet.app, so it doesn't update itself"
        )
        // A development CI artifact has a real version but no install.sh
        XCTAssertEqual(
            why(resolve(hasInstaller: false)),
            "this MacParakeet 1.2.3 isn't a GitHub release build (it has no install.sh), so it doesn't update itself")
    }

    func testTheseTestsAreADebugBuildThatNeverUpdates() {
        XCTAssertEqual(why(InstalledRelease.running()), "a debug build doesn't update itself")
    }

    func testTheNewestCompleteDownloadIsStaged() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
            "macparakeet-stage-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        for (version, complete) in [("1.0.1", true), ("1.0.10", true), ("1.0.20", false), ("notes", true)] {
            let macos = dir.appendingPathComponent("\(version)/MacParakeet.app/Contents/MacOS")
            try FileManager.default.createDirectory(at: macos, withIntermediateDirectories: true)
            if complete {
                let binary = macos.appendingPathComponent("MacParakeet")
                FileManager.default.createFile(
                    atPath: binary.path, contents: Data(), attributes: [.posixPermissions: 0o755])
            }
        }
        let release = try InstalledRelease.resolve(
            isDebugBuild: false, executable: app.appendingPathComponent("Contents/MacOS/MacParakeet"), environment: [:],
            home: URL(fileURLWithPath: "/Users/me"), stageDir: dir, readVersion: { _ in "1.0.0" },
            isReadable: { _ in true }
        ).get()
        let staged = await release.staged()
        XCTAssertEqual(staged, v("1.0.10"))
    }
}

@MainActor
final class UpdateControllerTests: XCTestCase {
    private func controller(_ source: FakeSource, current: String = "1.0.0") -> UpdateController {
        UpdateController(source: source, whyNot: "", current: v(current))
    }

    func testABackgroundCheckDownloadsANewerReleaseAndSaysItIsReady() async {
        let source = FakeSource(latest: latest("1.0.1"))
        let updates = controller(source)
        var shown: [UpdateNotice?] = []
        updates.onNoticeChange = { shown.append($0) }
        let wasOffline = await updates.checkInBackground()
        XCTAssertFalse(wasOffline)
        XCTAssertEqual(source.stagedCalls, [v("1.0.1")])
        XCTAssertEqual(updates.notice, UpdateNotice(text: "MacParakeet 1.0.1 is ready", canRestart: true))
        XCTAssertEqual(shown.last, UpdateNotice(text: "MacParakeet 1.0.1 is ready", canRestart: true))
        // The background download said nothing while it ran
        XCTAssertFalse(shown.contains { $0?.text.hasPrefix("Downloading") == true })

        // The same release isn't downloaded twice
        await updates.checkInBackground()
        XCTAssertEqual(source.stagedCalls, [v("1.0.1")])
    }

    func testABackgroundCheckWithoutNetworkSaysNothingAndAsksToTryAgainSoon() async {
        let source = FakeSource(latest: offline)
        let updates = controller(source)
        let wasOffline = await updates.checkInBackground()
        XCTAssertTrue(wasOffline)
        XCTAssertNil(updates.notice)

        source.set(latest: .failure(UpdateFailure("GitHub answered 500")))
        let stillOffline = await updates.checkInBackground()
        XCTAssertFalse(stillOffline)
        XCTAssertNil(updates.notice)
    }

    func testABackgroundCheckLeavesAnOlderOrUnfinishedReleaseAlone() async {
        let source = FakeSource(latest: latest("1.0.0"))
        let updates = controller(source)
        await updates.checkInBackground()
        source.set(latest: latest("1.0.1", ready: false))
        await updates.checkInBackground()
        XCTAssertEqual(source.stagedCalls, [])
        XCTAssertNil(updates.notice)
    }

    func testAFailedBackgroundDownloadSaysNothing() async {
        let source = FakeSource(latest: latest("1.0.1"))
        source.set(stageFails: true)
        let updates = controller(source)
        await updates.checkInBackground()
        XCTAssertNil(updates.notice)
    }

    func testARestartToUpdateDownloadsTheLatestSwapsItInAndQuits() async {
        let source = FakeSource(latest: latest("1.0.1"))
        let updates = controller(source)
        var quits = 0
        updates.requestQuit = { quits += 1 }
        await updates.checkInBackground()
        source.set(latest: latest("1.0.2"))
        let outcome = await updates.prepareRestart()
        XCTAssertEqual(outcome, .restart(v("1.0.2"), said: []))
        XCTAssertEqual(source.stagedCalls, [v("1.0.1"), v("1.0.2")])
        XCTAssertEqual(source.swapped, [v("1.0.2")])
        XCTAssertEqual(quits, 0, "preparing never quits")

        updates.restart()
        XCTAssertEqual(quits, 1)
        XCTAssertTrue(updates.relaunchOnTermination)
        XCTAssertEqual(updates.notice, UpdateNotice(text: "Restarting on MacParakeet 1.0.2…", canRestart: false))
        // A second request while restarting does nothing
        let again = await updates.prepareRestart()
        XCTAssertEqual(again, .failed("MacParakeet is restarting on 1.0.2 already"))

        updates.relaunchIfRequested()
        XCTAssertEqual(source.relaunches, 1)
        XCTAssertFalse(updates.relaunchOnTermination)
    }

    func testOnlyARequestedRestartRelaunches() {
        let source = FakeSource(latest: latest("1.0.1"))
        let updates = controller(source)
        updates.relaunchIfRequested()
        XCTAssertEqual(source.relaunches, 0, "a plain Quit never restarts MacParakeet")
    }

    func testACancelledQuitLeavesTheUpdateInstalledToRestartOnLater() async {
        let source = FakeSource(latest: latest("1.0.1"))
        let updates = controller(source)
        var quits = 0
        updates.requestQuit = { quits += 1 }
        _ = await updates.prepareRestart()
        updates.restart()
        updates.quitCancelled()
        XCTAssertFalse(updates.relaunchOnTermination)
        XCTAssertEqual(updates.notice, UpdateNotice(text: "MacParakeet 1.0.1 is installed", canRestart: true))
        updates.relaunchIfRequested()
        XCTAssertEqual(source.relaunches, 0)

        // Asking again restarts on what's installed, without downloading or swapping again
        let outcome = await updates.prepareRestart()
        XCTAssertEqual(outcome, .restart(v("1.0.1"), said: []))
        XCTAssertEqual(source.stagedCalls, [v("1.0.1")])
        XCTAssertEqual(source.swapped, [v("1.0.1")])
        updates.restart()
        XCTAssertEqual(quits, 2)

        // A background check doesn't download what's installed already
        updates.quitCancelled()
        await updates.checkInBackground()
        XCTAssertEqual(source.stagedCalls, [v("1.0.1")])
    }

    func testARestartToUpdateFallsBackToTheDownloadWhenItCantCheckOrDownload() async {
        let source = FakeSource(latest: latest("1.0.1"))
        let updates = controller(source)
        await updates.checkInBackground()
        source.set(latest: offline)
        let outcome = await updates.prepareRestart()
        XCTAssertEqual(
            outcome,
            .restart(
                v("1.0.1"), said: ["Can't check for updates (no network); installing the 1.0.1 downloaded already."]))

        let source2 = FakeSource(latest: latest("1.0.1"))
        let updates2 = controller(source2)
        await updates2.checkInBackground()
        source2.set(latest: latest("1.0.2"))
        source2.set(stageFails: true)
        let outcome2 = await updates2.prepareRestart()
        XCTAssertEqual(
            outcome2,
            .restart(
                v("1.0.1"),
                said: [
                    "Can't download MacParakeet 1.0.2 (the download broke); installing the 1.0.1 downloaded already."
                ]))
    }

    func testARestartToUpdateUsesADownloadTheCLIOrAnEarlierRunStaged() async {
        let source = FakeSource(latest: latest("1.0.1"), staged: v("1.0.1"))
        let updates = controller(source)
        let outcome = await updates.prepareRestart()
        XCTAssertEqual(outcome, .restart(v("1.0.1"), said: []))
        XCTAssertEqual(source.stagedCalls, [])
    }

    func testARestartToUpdateSaysWhatWentWrong() async {
        let upToDate = controller(FakeSource(latest: latest("1.0.0")))
        let upToDateOutcome = await upToDate.prepareRestart()
        XCTAssertEqual(upToDateOutcome, .upToDate("MacParakeet 1.0.0 is up to date."))
        XCTAssertNil(upToDate.notice)

        let updates = controller(FakeSource(latest: offline))
        let offlineOutcome = await updates.prepareRestart()
        XCTAssertEqual(offlineOutcome, .failed("no network"))
        XCTAssertEqual(updates.notice, UpdateNotice(text: "Can't update: no network", canRestart: false))

        let broken = FakeSource(latest: latest("1.0.1"))
        broken.set(swapFails: true)
        let updates2 = controller(broken)
        let brokenOutcome = await updates2.prepareRestart()
        XCTAssertEqual(brokenOutcome, .failed("can't install MacParakeet 1.0.1: the swap broke"))
        XCTAssertEqual(
            updates2.notice,
            UpdateNotice(text: "Can't update: can't install MacParakeet 1.0.1: the swap broke", canRestart: false))
        updates2.restart()
        XCTAssertFalse(updates2.relaunchOnTermination, "nothing is installed to restart on")

        let debug = UpdateController(source: nil, whyNot: "a debug build doesn't update itself", current: nil)
        XCTAssertEqual(debug.unavailableReason, "a debug build doesn't update itself")
        let debugOutcome = await debug.prepareRestart()
        XCTAssertEqual(debugOutcome, .failed("a debug build doesn't update itself"))
        let debugCheck = await debug.checkInBackground()
        XCTAssertFalse(debugCheck)
    }

    func testACheckThatWorksClearsAnEarlierFailure() async {
        let source = FakeSource(latest: offline)
        let updates = controller(source)
        _ = await updates.prepareRestart()
        XCTAssertEqual(updates.notice, UpdateNotice(text: "Can't update: no network", canRestart: false))
        source.set(latest: latest("1.0.0"))
        await updates.checkInBackground()
        XCTAssertNil(updates.notice)
    }

    func testTheCLIsSwapRestartsTheAppOnlyOntoANewerRelease() {
        let source = FakeSource(latest: latest("1.0.1"), installed: v("1.0.0"))
        let updates = controller(source)
        var quits = 0
        updates.requestQuit = { quits += 1 }
        updates.restartOnInstalledUpdate()
        XCTAssertEqual(quits, 0, "the app on disk is what runs")

        source.set(installed: v("1.0.1"))
        updates.restartOnInstalledUpdate()
        XCTAssertEqual(quits, 1)
        XCTAssertTrue(updates.relaunchOnTermination)
        XCTAssertEqual(updates.notice, UpdateNotice(text: "Restarting on MacParakeet 1.0.1…", canRestart: false))

        let debug = UpdateController(source: nil, whyNot: "a debug build doesn't update itself", current: nil)
        debug.requestQuit = { quits += 1 }
        debug.restartOnInstalledUpdate()
        XCTAssertEqual(quits, 1)
    }
}
