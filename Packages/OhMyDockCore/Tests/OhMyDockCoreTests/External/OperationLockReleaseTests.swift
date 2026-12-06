import Darwin
import Foundation
import Testing
@testable import OhMyDockCore

@Suite(.serialized) struct OperationLockReleaseTests {
    @Test func lockReleasedWhenHolderProcessDies() async throws {
        try await ExternalTestSupport.withSupportRoot { root in
        let lockURL = root.appendingPathComponent("operation.lock")
        FileManager.default.createFile(atPath: lockURL.path, contents: Data())

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = [
            "-c",
            """
            import fcntl, time
            f = open('\(lockURL.path)', 'a')
            fcntl.lockf(f.fileno(), fcntl.LOCK_EX)
            time.sleep(5)
            """,
        ]
        // Not `waitUntilExit()`: it spins the calling thread's run loop, and after an `await` this
        // test may be on another thread than the one that launched the process, where the
        // wake-up never arrives.
        let (exits, exit) = AsyncStream<Void>.makeStream()
        process.terminationHandler = { _ in exit.finish() }
        try process.run()
        let probe = try OperationLock(supportRoot: root)
        for _ in 0..<50 where !probe.isOperationHeld() {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(probe.isOperationHeld())
        process.terminate()
        for await _ in exits {}
        try await Task.sleep(for: .milliseconds(50))
        #expect(!probe.isOperationHeld())
        }
    }
}
