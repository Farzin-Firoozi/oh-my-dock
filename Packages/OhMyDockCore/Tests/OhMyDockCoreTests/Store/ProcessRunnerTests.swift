import Foundation
import Testing
@testable import OhMyDockCore

/// Runs harmless system commands only (`/bin/echo`, `/bin/sleep`, `/bin/sh`).
@Suite struct ProcessRunnerTests {
    @Test func capturesOutputAndExitStatus() async throws {
        let result = try await FoundationProcessRunner().run(
            executableURL: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "echo out; echo err >&2; exit 3"]
        )

        #expect(result.terminationStatus == 3)
        #expect(result.stdout == "out\n")
        #expect(result.standardError == "err\n")
    }

    @Test func aCommandThatExitsAtOnceIsReportedWithItsStatus() async throws {
        let result = try await FoundationProcessRunner(timeout: .seconds(30)).run(
            executableURL: URL(fileURLWithPath: "/usr/bin/true"),
            arguments: []
        )
        #expect(result.terminationStatus == 0)
    }

    /// A hung dockutil or `defaults` must not hold an apply (and its locks) forever.
    @Test func aHungCommandIsStoppedAndReported() async throws {
        let clock = ContinuousClock()
        let start = clock.now

        await #expect(throws: ProcessRunnerError.timedOut(executablePath: "/bin/sleep", seconds: 0)) {
            _ = try await FoundationProcessRunner(timeout: .milliseconds(200)).run(
                executableURL: URL(fileURLWithPath: "/bin/sleep"),
                arguments: ["30"]
            )
        }

        #expect(clock.now - start < .seconds(10))
    }

    @Test func largeOutputOnBothPipesIsCapturedWhole() async throws {
        // More than a pipe buffer holds: the output has to be drained while the command runs.
        let result = try await FoundationProcessRunner().run(
            executableURL: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "head -c 300000 /dev/zero | tr '\\0' a; head -c 200000 /dev/zero | tr '\\0' b >&2"]
        )

        #expect(result.terminationStatus == 0)
        #expect(result.stdout.count == 300_000)
        #expect(result.standardError.count == 200_000)
    }

    /// A process the command leaves behind keeps the pipes open; the result must not wait for it.
    @Test func aLeftoverChildHoldingThePipesDoesNotHoldTheResult() async throws {
        let clock = ContinuousClock()
        let start = clock.now

        let result = try await FoundationProcessRunner(outputGrace: .milliseconds(200)).run(
            executableURL: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "echo done; sleep 20 &"]
        )

        #expect(result.terminationStatus == 0)
        #expect(result.stdout == "done\n")
        #expect(clock.now - start < .seconds(10))
    }

    @Test func manyCommandsAtOnceAllFinish() async throws {
        let results = try await withThrowingTaskGroup(of: Int32.self) { group in
            for _ in 0..<32 {
                group.addTask {
                    try await FoundationProcessRunner().run(
                        executableURL: URL(fileURLWithPath: "/bin/sleep"),
                        arguments: ["0.1"]
                    ).terminationStatus
                }
            }
            return try await group.reduce(into: [Int32]()) { $0.append($1) }
        }
        #expect(results == Array(repeating: 0, count: 32))
    }
}
