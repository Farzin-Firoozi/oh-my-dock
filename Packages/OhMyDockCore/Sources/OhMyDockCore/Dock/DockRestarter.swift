import AppKit
import Foundation

public enum DockRestartError: Error, Equatable, Sendable {
    case launchFailed(executablePath: String, message: String)
    case commandFailed(exitStatus: Int32, standardError: String)
}

/// Restarts the Dock so it picks up written preferences. Backends never restart it
/// themselves (`--no-restart`), so a batch of edits costs one restart.
public protocol DockRestarting: Sendable {
    func restart() async throws
}

/// Tells whether the Dock process is up, so a restart can wait for the new one.
public protocol DockProcessProbing: Sendable {
    /// The pid of the running Dock once it has finished launching; nil while there is none.
    func launchedDockPID() -> Int32?
}

/// Looks the Dock up among the running applications.
public struct LiveDockProcessProbe: DockProcessProbing {
    public static let bundleIdentifier = "com.apple.dock"

    public init() {}

    public func launchedDockPID() -> Int32? {
        MainThread.run {
            NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleIdentifier)
                .first { !$0.isTerminated && $0.isFinishedLaunching }?
                .processIdentifier
        }
    }
}

/// Runs `/usr/bin/killall Dock`. Never construct this in tests.
///
/// With a `dockProcess` probe, `restart()` returns only once the *new* Dock has finished
/// launching (or `relaunchTimeout` has passed). `killall` itself returns as soon as the signal is
/// sent, long before launchd has started the Dock again; callers re-read the Dock right after a
/// restart to verify what it loaded, and without the wait that read sees the plist before the new
/// Dock has touched it. The probe also covers a Dock that is not running when the restart is
/// asked for (it is between two restarts): there is nothing to kill, and the Dock launchd is
/// about to start loads the new preferences anyway, so `killall`'s "no matching processes" is not
/// a failure.
///
/// Without a probe (`nil`, the default, and what the tests use) it only runs `killall`.
public struct LiveDockRestarter: DockRestarting {
    public static let executableURL = URL(fileURLWithPath: "/usr/bin/killall")
    public static let arguments = ["Dock"]

    private let processRunner: any ProcessRunner
    private let dockProcess: (any DockProcessProbing)?
    private let relaunchTimeout: Duration
    private let pollInterval: Duration

    public init(
        processRunner: any ProcessRunner = FoundationProcessRunner(),
        dockProcess: (any DockProcessProbing)? = nil,
        relaunchTimeout: Duration = .seconds(10),
        pollInterval: Duration = .milliseconds(50)
    ) {
        self.processRunner = processRunner
        self.dockProcess = dockProcess
        self.relaunchTimeout = relaunchTimeout
        self.pollInterval = pollInterval
    }

    public func restart() async throws {
        guard let dockProcess else {
            try await killDock()
            return
        }
        var previous = dockProcess.launchedDockPID()
        if previous == nil {
            // The Dock is between two restarts. The one coming up may have read the preferences
            // before the caller's last write, so let it finish launching and restart that one.
            await waitForRelaunch(after: nil, probe: dockProcess)
            previous = dockProcess.launchedDockPID()
        }
        do {
            try await killDock()
        } catch DockRestartError.commandFailed where previous == nil || dockProcess.launchedDockPID() != previous {
            // There was no Dock to signal: it never came up during the wait above, or it went away
            // between the probe and the signal. The one launchd starts next loads the new
            // preferences.
        }
        await waitForRelaunch(after: previous, probe: dockProcess)
    }

    /// Resolves when a Dock other than `previous` has finished launching. Gives up quietly after
    /// `relaunchTimeout`: the preferences are written either way, and the caller's own read-back
    /// decides whether the change took.
    private func waitForRelaunch(after previous: Int32?, probe: any DockProcessProbing) async {
        let deadline = ContinuousClock.now + relaunchTimeout
        let pollInterval = pollInterval
        // Detached, so a cancelled apply still waits: its rollback reads the Dock next.
        await Task.detached {
            while ContinuousClock.now < deadline {
                if let current = probe.launchedDockPID(), current != previous { return }
                try? await Task.sleep(for: pollInterval)
            }
        }.value
    }

    private func killDock() async throws {
        let result: ProcessResult
        do {
            result = try await processRunner.run(
                executableURL: Self.executableURL,
                arguments: Self.arguments
            )
        } catch {
            throw DockRestartError.launchFailed(
                executablePath: Self.executableURL.path,
                message: String(describing: error)
            )
        }
        guard result.terminationStatus == 0 else {
            throw DockRestartError.commandFailed(
                exitStatus: result.terminationStatus,
                standardError: result.standardError
            )
        }
    }
}

/// Restarts nothing. For `.file` targets and tests.
public struct NoopDockRestarter: DockRestarting {
    public init() {}

    public func restart() async throws {}
}
