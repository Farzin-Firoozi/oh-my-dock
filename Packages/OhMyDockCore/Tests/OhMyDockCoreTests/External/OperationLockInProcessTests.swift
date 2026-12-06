import Foundation
import Testing
@testable import OhMyDockCore

/// fcntl locks never conflict within one process, so `OperationLock` has to keep two exclusive
/// holders in the same process apart itself (the app's Dock change and its editor's store write).
@Suite(.serialized) struct OperationLockInProcessTests {
    private actor Overlap {
        private(set) var running = 0
        private(set) var maxRunning = 0
        private(set) var order: [String] = []

        func enter(_ name: String) {
            running += 1
            maxRunning = max(maxRunning, running)
            order.append(name)
        }

        func leave() { running -= 1 }
    }

    @Test func twoExclusiveHoldersInOneProcessDoNotOverlap() async throws {
        try await ExternalTestSupport.withSupportRoot { root in
            let locks = try OperationLock(supportRoot: root)
            let overlap = Overlap()

            let first = Task {
                try await locks.withMutationLocks(timeout: .seconds(5)) {
                    await overlap.enter("mutation")
                    try await Task.sleep(for: .milliseconds(200))
                    await overlap.leave()
                }
            }
            while await overlap.running == 0 { try await Task.sleep(for: .milliseconds(5)) }
            #expect(locks.isOperationHeld())

            // Like the editor's store write: not refused by the preview lock, but it must wait.
            try await locks.withExclusiveOperation(timeout: .seconds(5), refuseWhenPreviewHeld: false) {
                await overlap.enter("store write")
                await overlap.leave()
            }
            try await first.value

            #expect(await overlap.maxRunning == 1)
            #expect(await overlap.order == ["mutation", "store write"])
            #expect(!locks.isOperationHeld())
        }
    }

    @Test func aSecondExclusiveHolderTimesOutInsteadOfSharingTheLock() async throws {
        try await ExternalTestSupport.withSupportRoot { root in
            let locks = try OperationLock(supportRoot: root)
            let overlap = Overlap()

            let first = Task {
                try await locks.withExclusiveOperation(timeout: .seconds(5), refuseWhenPreviewHeld: false) {
                    await overlap.enter("first")
                    try await Task.sleep(for: .milliseconds(300))
                    await overlap.leave()
                }
            }
            while await overlap.running == 0 { try await Task.sleep(for: .milliseconds(5)) }

            await #expect(throws: OperationLockError.self) {
                try await locks.withExclusiveOperation(timeout: .zero, refuseWhenPreviewHeld: false) {
                    await overlap.enter("second")
                    await overlap.leave()
                }
            }
            // The refused holder must not have released the lock the first one still holds.
            #expect(locks.isOperationHeld())
            try await first.value

            #expect(await overlap.order == ["first"])
            #expect(!locks.isOperationHeld())
        }
    }

    @Test func theLockIsFreeAgainAfterAHolderThrows() async throws {
        try await ExternalTestSupport.withSupportRoot { root in
            let locks = try OperationLock(supportRoot: root)
            struct Boom: Error {}

            await #expect(throws: Boom.self) {
                try await locks.withMutationLocks(timeout: .zero) { throw Boom() }
            }

            #expect(!locks.isOperationHeld())
            #expect(!locks.isPreviewHeld())
            try await locks.withMutationLocks(timeout: .zero) {}
        }
    }

    /// A read lock taken on the same descriptor would replace this process's exclusive lock, and
    /// releasing it would drop that lock while the Dock change is still running.
    @Test func aReaderWaitsForAnExclusiveHolderAndDoesNotReleaseItsLock() async throws {
        try await ExternalTestSupport.withSupportRoot { root in
            let locks = try OperationLock(supportRoot: root)
            let overlap = Overlap()
            let release = Latch()

            let writer = Task {
                try await locks.withMutationLocks(timeout: .seconds(5)) {
                    await overlap.enter("mutation")
                    await release.wait()
                    await overlap.leave()
                }
            }
            while await overlap.running == 0 { try await Task.sleep(for: .milliseconds(5)) }

            await #expect(throws: OperationLockError.self) {
                try await locks.withSharedOperation(timeout: .zero) {}
            }
            #expect(locks.isOperationHeld())

            let reader = Task {
                try await locks.withSharedOperation(timeout: .seconds(5)) {
                    await overlap.enter("reader")
                    await overlap.leave()
                }
            }
            await release.open()
            try await reader.value
            try await writer.value

            #expect(await overlap.maxRunning == 1)
            #expect(await overlap.order == ["mutation", "reader"])
        }
    }

    @Test func readersShareTheLockAndAWriterWaitsForTheLastOne() async throws {
        try await ExternalTestSupport.withSupportRoot { root in
            let locks = try OperationLock(supportRoot: root)
            let overlap = Overlap()
            let release = Latch()

            let slowReader = Task {
                try await locks.withSharedOperation(timeout: .seconds(5)) {
                    await overlap.enter("slow reader")
                    await release.wait()
                    await overlap.leave()
                }
            }
            while await overlap.running == 0 { try await Task.sleep(for: .milliseconds(5)) }

            // A second reader gets in alongside the first, and leaves first.
            try await locks.withSharedOperation(timeout: .zero) {
                await overlap.enter("quick reader")
                await overlap.leave()
            }
            #expect(await overlap.maxRunning == 2)

            // The quick reader leaving must not have unlocked for the slow one.
            await #expect(throws: OperationLockError.self) {
                try await locks.withExclusiveOperation(timeout: .zero, refuseWhenPreviewHeld: false) {}
            }
            await release.open()
            try await locks.withExclusiveOperation(timeout: .seconds(5), refuseWhenPreviewHeld: false) {
                #expect(await overlap.running == 0)
            }
            try await slowReader.value
        }
    }
}

/// Holds its waiters until it is opened, so a test decides when a lock holder lets go.
private actor Latch {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        waiters.forEach { $0.resume() }
        waiters = []
    }
}
