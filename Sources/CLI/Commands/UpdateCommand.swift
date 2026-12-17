import AppKit
import ArgumentParser
import Darwin
import Foundation
import MacParakeetCore

/// `macparakeet-cli update`: what the menu's Restart to update does, from the command line.
/// docs/distribution.md "Updates".
struct UpdateCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "update",
        abstract:
            "Update MacParakeet and this CLI to the latest GitHub release, and restart a running MacParakeet on it."
    )

    func run() async throws {
        let controller = await UpdateController.forRunningBuild()
        let lines = await Self.update(controller: controller)
        for line in lines.notes { printErr(line) }
        if let failure = lines.failure {
            printErr("Can't update: \(failure)")
            throw ExitCode.failure
        }
        for line in lines.result { print(line) }
    }

    struct Lines: Equatable {
        var notes: [String] = []
        var result: [String] = []
        var failure: String?
    }

    /// Checks, downloads unless that's done, swaps, and asks a running MacParakeet to restart on
    /// the new version
    @MainActor
    static func update(
        controller: UpdateController,
        restartRunningApp: (ReleaseVersion) async -> String = restartRunningApp(on:)
    ) async -> Lines {
        controller.onBusyChange = { busy in
            switch busy {
            case .checking: printErr("Checking for updates…")
            case .downloading(let version): printErr("Downloading MacParakeet \(version)…")
            case .restarting, nil: break
            }
        }
        switch await controller.prepareRestart() {
        case .upToDate(let message):
            return Lines(result: [message])
        case .failed(let why):
            return Lines(failure: why)
        case .restart(let version, let said):
            return Lines(
                notes: said,
                result: ["Installed MacParakeet \(version).", await restartRunningApp(version)]
            )
        }
    }

    /// The running MacParakeet restarts itself through its normal Quit path, which may first ask
    /// about an active meeting recording, so this only asks and waits a while for it to quit.
    static func restartRunningApp(on version: ReleaseVersion) async -> String {
        let pids = NSRunningApplication.runningApplications(withBundleIdentifier: InstalledRelease.bundleIdentifier)
            .map(\.processIdentifier)
        guard !pids.isEmpty else { return "MacParakeet isn't running; it opens on \(version) next time." }
        DistributedNotificationCenter.default().postNotificationName(
            .macParakeetRestartToUpdate, object: nil, userInfo: nil, deliverImmediately: true)
        for _ in 0..<600 {
            if pids.allSatisfy({ kill($0, 0) == -1 && errno == ESRCH }) {
                return "MacParakeet is restarting on \(version)."
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return
            "MacParakeet hasn't quit yet (it may be asking about a meeting recording); it restarts on \(version) once it quits. If it doesn't, quit and reopen it."
    }
}
