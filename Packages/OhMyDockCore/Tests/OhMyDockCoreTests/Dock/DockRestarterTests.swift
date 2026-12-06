import Foundation
import Testing
@testable import OhMyDockCore

/// `LiveDockRestarter` is only ever given a recording runner here; `killall Dock` is never run.
@Suite struct DockRestarterTests {
    @Test func liveRestarterRunsKillallDock() async throws {
        let runner = ScriptedProcessRunner()

        try await LiveDockRestarter(processRunner: runner).restart()

        #expect(runner.calls == [
            ScriptedProcessRunner.Call(
                executableURL: URL(fileURLWithPath: "/usr/bin/killall"),
                arguments: ["Dock"]
            ),
        ])
    }

    @Test func nonZeroExitIsReported() async throws {
        let runner = ScriptedProcessRunner { _, _ in
            ProcessResult(terminationStatus: 1, standardError: "No matching processes")
        }

        await #expect(throws: DockRestartError.commandFailed(exitStatus: 1, standardError: "No matching processes")) {
            try await LiveDockRestarter(processRunner: runner).restart()
        }
    }

    @Test func launchFailureIsReported() async throws {
        let runner = ScriptedProcessRunner { _, _ in throw ScriptedProcessRunner.LaunchError() }

        let error = await #expect(throws: DockRestartError.self) {
            try await LiveDockRestarter(processRunner: runner).restart()
        }

        guard case let .launchFailed(path, _)? = error else {
            Issue.record("Expected launchFailed, got \(String(describing: error))")
            return
        }
        #expect(path == "/usr/bin/killall")
    }

    @Test func noopRestarterDoesNothing() async throws {
        let restarter: any DockRestarting = NoopDockRestarter()
        try await restarter.restart()
    }

    @Test func staticCommandIsKillallDock() {
        #expect(LiveDockRestarter.executableURL.path == "/usr/bin/killall")
        #expect(LiveDockRestarter.arguments == ["Dock"])
    }

    // MARK: Waiting for the new Dock

    /// A scripted Dock: `pids` is what each successive probe sees (the last value repeats).
    private final class ScriptedDock: DockProcessProbing, @unchecked Sendable {
        private let lock = NSLock()
        private var pids: [Int32?]
        private(set) var probes = 0

        init(_ pids: [Int32?]) { self.pids = pids }

        func launchedDockPID() -> Int32? {
            lock.lock()
            defer { lock.unlock() }
            probes += 1
            return pids.count > 1 ? pids.removeFirst() : pids[0]
        }
    }

    @Test func restartReturnsOnlyOnceTheNewDockHasLaunched() async throws {
        let runner = ScriptedProcessRunner()
        // Old Dock, then nothing while launchd restarts it, then the new one.
        let dock = ScriptedDock([100, nil, nil, nil, 200])

        try await LiveDockRestarter(
            processRunner: runner, dockProcess: dock, pollInterval: .milliseconds(1)
        ).restart()

        #expect(runner.argumentLists == [["Dock"]])
        #expect(dock.probes >= 5)
        #expect(dock.launchedDockPID() == 200)
    }

    /// The Dock is between two restarts: `killall` finding nothing must not fail the apply (and
    /// with it the rollback). The Dock coming up is restarted once it is there.
    @Test func aDockThatIsNotRunningIsWaitedForThenRestarted() async throws {
        let runner = ScriptedProcessRunner()
        let dock = ScriptedDock([nil, nil, 300, 300, nil, 400])

        try await LiveDockRestarter(
            processRunner: runner, dockProcess: dock, pollInterval: .milliseconds(1)
        ).restart()

        #expect(runner.argumentLists == [["Dock"]])
        #expect(dock.launchedDockPID() == 400)
    }

    @Test func killallFindingNoDockIsNotAFailureWhenTheDockIsAlreadyRestarting() async throws {
        let runner = ScriptedProcessRunner { _, _ in
            ProcessResult(terminationStatus: 1, standardError: "No matching processes")
        }
        // Seen running, gone by the time killall ran, then the new one.
        let dock = ScriptedDock([100, nil, 200])

        try await LiveDockRestarter(
            processRunner: runner, dockProcess: dock, pollInterval: .milliseconds(1)
        ).restart()

        #expect(runner.calls.count == 1)
    }

    @Test func aDockThatNeverComesUpIsNotAFailure() async throws {
        let runner = ScriptedProcessRunner { _, _ in
            ProcessResult(terminationStatus: 1, standardError: "No matching processes")
        }
        let dock = ScriptedDock([nil])

        try await LiveDockRestarter(
            processRunner: runner, dockProcess: dock,
            relaunchTimeout: .milliseconds(30), pollInterval: .milliseconds(1)
        ).restart()

        #expect(runner.calls.count == 1)
    }

    @Test func aFailedKillallOfARunningDockIsStillReported() async throws {
        let runner = ScriptedProcessRunner { _, _ in
            ProcessResult(terminationStatus: 1, standardError: "not permitted")
        }
        let dock = ScriptedDock([100])

        await #expect(throws: DockRestartError.commandFailed(exitStatus: 1, standardError: "not permitted")) {
            try await LiveDockRestarter(
                processRunner: runner, dockProcess: dock, pollInterval: .milliseconds(1)
            ).restart()
        }
    }

    @Test func aDockThatNeverComesBackDoesNotHangTheRestart() async throws {
        let runner = ScriptedProcessRunner()
        let dock = ScriptedDock([100])
        let clock = ContinuousClock()

        let elapsed = try await clock.measure {
            try await LiveDockRestarter(
                processRunner: runner, dockProcess: dock,
                relaunchTimeout: .milliseconds(100), pollInterval: .milliseconds(5)
            ).restart()
        }

        #expect(elapsed >= .milliseconds(100))
        #expect(elapsed < .seconds(5))
    }

    /// A cancelled apply rolls back next and reads the Dock: the restart must not return early.
    @Test func cancellationDoesNotCutTheWaitShort() async throws {
        let runner = ScriptedProcessRunner()
        let dock = ScriptedDock([100])
        let restarter = LiveDockRestarter(
            processRunner: runner, dockProcess: dock,
            relaunchTimeout: .milliseconds(150), pollInterval: .milliseconds(5)
        )
        let clock = ContinuousClock()
        let start = clock.now

        let task = Task { try await restarter.restart() }
        task.cancel()
        try await task.value

        #expect(clock.now - start >= .milliseconds(150))
    }
}
