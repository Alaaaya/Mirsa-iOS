import Foundation

@MainActor enum PersonalProjectDraftWriter { static func flushAll() throws {} }
enum TestError: Error { case expected }
@main struct OwnershipTests {
    @MainActor static func main() async throws {
        var checks = 0
        func expectThrow(_ body: () throws -> Void) {
            do { try body(); fatalError("expected rejection") } catch { checks += 1 }
        }
        let unconfigured = PortableBackup43Ownership()
        expectThrow { try unconfigured.requireRecovered() }
        expectThrow { _ = try unconfigured.beginMutation() }
        var recovered = 0
        let gate = PortableBackup43Ownership()
        try gate.configureStartupRecovery { recovered += 1 }
        try gate.requireRecovered(); try gate.requireRecovered()
        precondition(recovered == 1); checks += 1
        expectThrow { try gate.configureStartupRecovery {} }
        let first = try gate.beginMutation()
        do { try await gate.beginExclusiveAccess(); fatalError("active writer not fenced") } catch { checks += 1 }
        await Task.yield()
        do { try await gate.beginExclusiveAccess(); fatalError("await lost writer") } catch { checks += 1 }
        gate.endMutation(first); gate.endMutation(first)
        try await gate.beginExclusiveAccess()
        expectThrow { _ = try gate.beginMutation() }
        expectThrow { _ = try gate.beginDraftFlush() }
        do { try await gate.beginExclusiveAccess(); fatalError("nested exclusive") } catch { checks += 1 }
        try gate.requireExclusiveAccess()
        gate.endExclusiveAccess()
        expectThrow { try gate.requireExclusiveAccess() }
        let next = try gate.beginMutation(); gate.endMutation(next)
        var flushing: PortableBackup43Ownership!
        var flushed = false
        flushing = PortableBackup43Ownership {
            expectThrow { _ = try flushing.beginMutation() }
            let token = try flushing.beginDraftFlush()
            flushing.endMutation(token)
            flushed = true
        }
        try flushing.configureStartupRecovery {}
        try await flushing.beginExclusiveAccess()
        precondition(flushed); checks += 1
        flushing.endExclusiveAccess()
        let failedFlush = PortableBackup43Ownership { throw TestError.expected }
        try failedFlush.configureStartupRecovery {}
        do { try await failedFlush.beginExclusiveAccess(); fatalError("flush failure ignored") } catch { checks += 1 }
        let afterFailure = try failedFlush.beginMutation(); failedFlush.endMutation(afterFailure)
        let failedRecovery = PortableBackup43Ownership()
        var attempts = 0
        try failedRecovery.configureStartupRecovery { attempts += 1; throw TestError.expected }
        expectThrow { try failedRecovery.requireRecovered() }
        expectThrow { try failedRecovery.requireRecovered() }
        precondition(attempts == 1); checks += 1
        expectThrow { _ = try failedRecovery.beginMutation() }
        let cancelled = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            do { try await gate.beginExclusiveAccess(); fatalError("cancelled exclusive acquired") } catch { checks += 1 }
        }
        await cancelled.value
        let afterCancel = try gate.beginMutation(); gate.endMutation(afterCancel)
        // Two simultaneous normal writers must BOTH finish before snapshot.
        let one = try gate.beginMutation(), two = try gate.beginMutation()
        gate.endMutation(one)
        do { try await gate.beginExclusiveAccess(); fatalError("second writer forgotten") } catch { checks += 1 }
        gate.endMutation(two)
        try await gate.beginExclusiveAccess(); gate.endExclusiveAccess()
        try await gate.beginExclusiveAccess()
        gate.failClosedAfterRestore()
        gate.endExclusiveAccess()
        expectThrow { _ = try gate.beginMutation() }
        expectThrow { try gate.requireRecovered() }
        do { try await gate.beginExclusiveAccess(); fatalError("reload failure reopened") } catch { checks += 1 }
        print("ownership checks PASS \(checks)")
    }
}
