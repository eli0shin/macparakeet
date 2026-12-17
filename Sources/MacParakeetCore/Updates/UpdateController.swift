import Foundation
import os

/// What the menu bar menu says about updates
public struct UpdateNotice: Equatable, Sendable {
    public let text: String
    /// Whether it offers "Restart to update"
    public let canRestart: Bool

    public init(text: String, canRestart: Bool) {
        self.text = text
        self.canRestart = canRestart
    }
}

public enum UpdateBusy: Equatable, Sendable {
    case checking
    case downloading(ReleaseVersion)
    case restarting(ReleaseVersion)
}

/// What a restart to update found
public enum UpdateOutcome: Equatable, Sendable {
    case upToDate(String)
    case failed(String)
    /// The version is swapped in; the caller restarts MacParakeet on it
    case restart(ReleaseVersion, said: [String])
}

/// What a restart to update does, given the latest release and what's downloaded already
public enum UpdatePlan: Equatable, Sendable {
    case upToDate
    case download(ReleaseVersion)
    case install(ReleaseVersion, note: String?)
    case fail(String)
}

public func updatePlan(
    current: ReleaseVersion,
    latest: Result<LatestRelease, UpdateFailure>,
    ready: ReleaseVersion?
) -> UpdatePlan {
    let ready = ready.flatMap { $0 > current ? $0 : nil }
    switch latest {
    case .success(let latest):
        if latest.version <= current { return .upToDate }
        if let ready, ready >= latest.version { return .install(ready, note: nil) }
        if latest.ready { return .download(latest.version) }
        if let ready {
            return .install(
                ready,
                note:
                    "MacParakeet \(latest.version) is out, but its download isn't up yet; installing the \(ready) downloaded already."
            )
        }
        return .fail("MacParakeet \(latest.version) is out, but its download isn't up yet; try again in a few minutes")
    case .failure(let failure):
        if let ready {
            return .install(
                ready, note: "Can't check for updates (\(failure.why)); installing the \(ready) downloaded already.")
        }
        return .fail(failure.why)
    }
}

/// A moment on both clocks: one runs while the Mac sleeps, the other stops
public struct UpdateMoment: Sendable {
    let continuous: ContinuousClock.Instant
    let suspending: SuspendingClock.Instant

    static var now: UpdateMoment { UpdateMoment(continuous: .now, suspending: .now) }

    func since(_ earlier: UpdateMoment) -> UpdateElapsed {
        UpdateElapsed(
            continuous: earlier.continuous.duration(to: continuous),
            suspending: earlier.suspending.duration(to: suspending))
    }
}

public struct UpdateElapsed: Sendable {
    public let continuous: Duration
    public let suspending: Duration

    public init(continuous: Duration, suspending: Duration) {
        self.continuous = continuous
        self.suspending = suspending
    }
}

/// The clock that stops while the Mac sleeps fell this far behind the one that doesn't: it slept
private let slept: Duration = .seconds(60)

/// Whether the next check is due: an hour since the last, no network at the last (so each look
/// tries again, and the check runs as soon as the network is back), or the Mac woke from sleep
/// since the last look
public func updateCheckDue(every: Duration, sinceCheck: UpdateElapsed, sinceLook: UpdateElapsed, offline: Bool) -> Bool
{
    offline || sinceCheck.continuous >= every || sinceLook.continuous > sinceLook.suspending + slept
}

/// An installed release checks for a newer one when it starts, every hour, and after the Mac
/// wakes, downloads it in the background without asking, and says in the menu that it's ready.
/// MacParakeet only restarts on it when asked: the menu's "Restart to update", or
/// `macparakeet-cli update`. docs/distribution.md "Updates".
@MainActor
public final class UpdateController {
    public nonisolated static let checkEvery: Duration = .seconds(60 * 60)
    nonisolated static let lookEvery: Duration = .seconds(30)

    private let source: (any UpdateSource)?
    private let whyNot: String
    private let current: ReleaseVersion?
    private let logger = Logger(subsystem: "com.macparakeet", category: "Updates")

    /// Says what the menu should show whenever that changes
    public var onNoticeChange: ((UpdateNotice?) -> Void)?
    /// Says when a check, download or restart starts or ends (the CLI prints it)
    public var onBusyChange: ((UpdateBusy?) -> Void)?
    /// Quits MacParakeet through its normal Quit path, which may ask about an active recording
    public var requestQuit: (() -> Void)?

    /// A download staged and checked, newer than what runs
    public private(set) var ready: ReleaseVersion? { didSet { publish() } }
    /// A version swapped in whose restart hasn't happened: the quit was cancelled
    public private(set) var installed: ReleaseVersion? { didSet { publish() } }
    public private(set) var busy: UpdateBusy? {
        didSet {
            publish()
            if busy != oldValue { onBusyChange?(busy) }
        }
    }
    public private(set) var failure: String? { didSet { publish() } }
    /// MacParakeet quits to restart on `installed`; `applicationWillTerminate` relaunches it
    public private(set) var relaunchOnTermination = false
    /// A restart to update asked for the download in progress
    private var byHand = false { didSet { publish() } }
    private var started = false
    /// The last background check found no network; it's tried every 30 s, and logged once
    private var wasOffline = false

    // One check, download or swap at a time
    private var locked = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    public init(source: (any UpdateSource)?, whyNot: String, current: ReleaseVersion?) {
        self.source = source
        self.whyNot = whyNot
        self.current = current
    }

    /// The running app or CLI's controller: an installed release updates, anything else says why not
    public static func forRunningBuild() -> UpdateController {
        switch InstalledRelease.running() {
        case .success(let release):
            return UpdateController(source: release, whyNot: "", current: release.version)
        case .failure(let failure):
            return UpdateController(source: nil, whyNot: failure.why, current: nil)
        }
    }

    /// Why this build doesn't update itself, when it doesn't
    public var unavailableReason: String? { source == nil ? whyNot : nil }

    public var notice: UpdateNotice? {
        switch busy {
        case .checking: return UpdateNotice(text: "Checking for updates…", canRestart: false)
        case .downloading(let version) where byHand:
            return UpdateNotice(text: "Downloading MacParakeet \(version)…", canRestart: false)
        case .restarting(let version):
            return UpdateNotice(text: "Restarting on MacParakeet \(version)…", canRestart: false)
        case .downloading, nil: break
        }
        if let failure {
            return UpdateNotice(text: "Can't update: \(failure)", canRestart: ready != nil || installed != nil)
        }
        if let installed { return UpdateNotice(text: "MacParakeet \(installed) is installed", canRestart: true) }
        if let ready { return UpdateNotice(text: "MacParakeet \(ready) is ready", canRestart: true) }
        return nil
    }

    private func publish() {
        onNoticeChange?(notice)
    }

    /// The version updates compare against: what runs, or what's swapped in to run next
    private var baseline: ReleaseVersion? { installed ?? current }

    public func start() {
        guard let source, current != nil, !started else { return }
        started = true
        Task { @MainActor [weak self] in
            if let staged = await source.staged(), let baseline = self?.baseline, staged > baseline {
                self?.ready = staged
            }
            while let self {
                let offline = await self.checkInBackground()
                let checked = UpdateMoment.now
                var looked = checked
                while true {
                    try? await Task.sleep(for: Self.lookEvery)
                    let now = UpdateMoment.now
                    if updateCheckDue(
                        every: Self.checkEvery, sinceCheck: now.since(checked), sinceLook: now.since(looked),
                        offline: offline)
                    {
                        break
                    }
                    looked = now
                }
            }
        }
    }

    /// A check on its own: a newer release is downloaded, and failures are only logged. Returns
    /// whether there was no network.
    @discardableResult
    public func checkInBackground() async -> Bool {
        guard let source, let baseline else { return false }
        if locked || busy != nil { return false }  // A restart to update is under way
        await lock()
        defer { unlock() }
        switch await source.latest() {
        case .failure(let failure):
            if !(failure.offline && wasOffline) {
                logger.notice("update check failed (offline: \(failure.offline)): \(failure.why, privacy: .public)")
            }
            wasOffline = failure.offline
            return failure.offline
        case .success(let latest):
            wasOffline = false
            failure = nil  // A check that worked replaces what an earlier one couldn't do
            let decision: String =
                switch true {
                case latest.version <= baseline: "up to date"
                case ready.map({ $0 >= latest.version }) == true: "downloaded already"
                case !latest.ready: "its download isn't up yet"
                default: "download"
                }
            logger.notice(
                "update check: running \(baseline, privacy: .public), latest \(latest.version, privacy: .public): \(decision, privacy: .public)"
            )
            guard decision == "download" else { return false }
            busy = .downloading(latest.version)
            let staged = await source.stage(latest.version)
            busy = nil
            switch staged {
            case .success:
                logger.notice("downloaded MacParakeet \(latest.version, privacy: .public)")
                failure = nil
                ready = latest.version
            case .failure(let failure):
                logger.error("download of \(latest.version, privacy: .public) failed: \(failure.why, privacy: .public)")
            }
            return false
        }
    }

    /// The menu's "Restart to update" and `macparakeet-cli update`: checks for the latest release,
    /// since one may have come out after what's downloaded, downloads it unless that's done, and
    /// swaps it in. On `.restart`, the caller restarts MacParakeet (`restart()`).
    public func prepareRestart() async -> UpdateOutcome {
        guard let source, let current, let baseline else { return .failed(whyNot) }
        if case .restarting(let version) = busy { return .failed("MacParakeet is restarting on \(version) already") }
        await lock()
        defer { unlock() }
        failure = nil
        busy = .checking
        var said: [String] = []
        let staged: ReleaseVersion?
        if let ready {
            staged = ready
        } else {
            staged = await source.staged()  // The CLI or an earlier run may have downloaded one
        }
        let latest = await source.latest()
        let plan = updatePlan(current: baseline, latest: latest, ready: staged)
        logger.notice(
            "restart to update: running \(current, privacy: .public), plan \(String(describing: plan), privacy: .public)"
        )
        let version: ReleaseVersion
        switch plan {
        case .upToDate:
            if let installed {
                busy = nil
                return .restart(installed, said: [])
            }
            busy = nil
            ready = nil
            return .upToDate("MacParakeet \(current) is up to date.")
        case .fail(let why):
            if let installed {
                busy = nil
                return .restart(
                    installed,
                    said: ["Can't check for updates (\(why)); restarting on the \(installed) installed already."])
            }
            return fail(why)
        case .install(let ready, let note):
            if let note { said.append(note) }
            version = ready
        case .download(let latest):
            byHand = true
            busy = .downloading(latest)
            let stagedLatest = await source.stage(latest)
            byHand = false
            switch (stagedLatest, staged.flatMap { $0 > baseline ? $0 : nil }) {
            case (.success, _):
                ready = latest
                version = latest
            case (.failure(let failure), let ready?):
                said.append(
                    "Can't download MacParakeet \(latest) (\(failure.why)); installing the \(ready) downloaded already."
                )
                version = ready
            case (.failure(let failure), nil):
                if let installed {
                    busy = nil
                    said.append(
                        "Can't download MacParakeet \(latest) (\(failure.why)); restarting on the \(installed) installed already."
                    )
                    return .restart(installed, said: said)
                }
                return fail("can't download MacParakeet \(latest): \(failure.why)")
            }
        }
        busy = .restarting(version)
        switch await source.swap(version) {
        case .success(let notes):
            logger.notice("installed MacParakeet \(version, privacy: .public)")
            ready = nil
            installed = version
            busy = nil
            return .restart(version, said: said + notes)
        case .failure(let failure):
            ready = nil
            return fail("can't install MacParakeet \(version): \(failure.why)")
        }
    }

    private func fail(_ why: String) -> UpdateOutcome {
        logger.error("update failed: \(why, privacy: .public)")
        busy = nil
        failure = why
        return .failed(why)
    }

    /// Restarts MacParakeet on the version swapped in: quits through the normal Quit path, and
    /// `applicationWillTerminate` relaunches it (`relaunchIfRequested`). A quit the user cancels
    /// (`quitCancelled`) leaves it installed, to restart on later.
    public func restart() {
        guard let installed else { return }
        relaunchOnTermination = true
        busy = .restarting(installed)
        requestQuit?()
    }

    /// The quit a restart asked for didn't happen (the user kept a recording going, say)
    public func quitCancelled() {
        guard relaunchOnTermination else { return }
        relaunchOnTermination = false
        if case .restarting = busy { busy = nil }
    }

    /// From `applicationWillTerminate`: starts the installed app once this process has ended
    public func relaunchIfRequested() {
        guard relaunchOnTermination, let source else { return }
        relaunchOnTermination = false
        do {
            try source.relaunchAfterExit()
            logger.notice("restarting on MacParakeet \(self.installed?.description ?? "?", privacy: .public)")
        } catch {
            logger.error("can't restart: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// `macparakeet-cli update` swapped a newer release in and asks this app to restart on it.
    /// Nothing happens unless the app on disk is a newer release than this one.
    public func restartOnInstalledUpdate() {
        guard let source, let current, let onDisk = source.installedVersion(), onDisk > current else { return }
        if case .restarting = busy { return }
        if let ready, ready <= onDisk { self.ready = nil }
        installed = onDisk
        failure = nil
        restart()
    }

    private func lock() async {
        if locked {
            await withCheckedContinuation { waiting.append($0) }
        }
        locked = true
    }

    private func unlock() {
        if waiting.isEmpty {
            locked = false
        } else {
            waiting.removeFirst().resume()  // Stays locked for the next one
        }
    }
}

extension Notification.Name {
    /// Posted by `macparakeet-cli update` after it swaps a newer release in, so a running
    /// MacParakeet restarts on it
    public static let macParakeetRestartToUpdate = Notification.Name("com.macparakeet.MacParakeet.restartToUpdate")
}
