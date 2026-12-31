import Foundation
#if canImport(os)
import os
#endif

/// Runs one provider's `refresh()` or hourly reads under a hard deadline, answering nil when the
/// deadline wins.
///
/// A provider that never returns — a subprocess that doesn't exit, a credential read that blocks — used
/// to hold the store's in-flight entry forever, so the dashboard spinner turned for the rest of the
/// session. The refresh therefore runs in its own task: when the deadline wins we cancel that task and
/// stop waiting for it. Structured concurrency can't do this — a `TaskGroup` still waits for a child
/// that ignores cancellation, which is exactly the case being bounded.
///
/// Uses `SuspendingClock` so time spent asleep (macOS sleep) or suspended in the background (iOS) does
/// not count toward the deadline and trigger bogus "Refresh timed out" errors on resume.
///
/// Cancelling the refresh is best-effort (it only lands where the provider's own work is
/// cancellation-aware). What the deadline guarantees is that the *store* stops waiting.
@MainActor
enum ProviderRefreshDeadline {
    static func run<T: Sendable>(timeout: TimeInterval, _ operation: @escaping @MainActor @Sendable () async -> T) async -> T? {
        let work = Task { @MainActor in
            await operation()
        }
        let claim = ContinuationClaim()
        let deadlineHolder = TaskHolder()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<T?, Never>) in
                let deadline = Task.detached {
                    try? await Task.sleep(for: .seconds(timeout), clock: .suspending)
                    guard !Task.isCancelled, claim.claim() else { return }
                    work.cancel()
                    continuation.resume(returning: nil)
                }
                deadlineHolder.set(deadline)
                Task { @MainActor in
                    let result = await work.value
                    deadline.cancel()
                    guard claim.claim() else { return }
                    continuation.resume(returning: result)
                }
            }
        } onCancel: {
            // Forward cancellation to both the provider work and the deadline timer so cancelling a
            // refresh pass (for example when iOS moves to the background) never races into a timeout.
            deadlineHolder.cancel()
            work.cancel()
        }
    }
}

private struct ContinuationClaim: Sendable {
    private let claimed = OSAllocatedUnfairLock(initialState: false)

    func claim() -> Bool {
        claimed.withLock { claimed in
            if claimed { return false }
            claimed = true
            return true
        }
    }
}

private final class TaskHolder: @unchecked Sendable {
    private let state = OSAllocatedUnfairLock<(task: Task<Void, Never>?, cancelled: Bool)>(initialState: (nil, false))

    func set(_ task: Task<Void, Never>) {
        let shouldCancel = state.withLock { state -> Bool in
            state.task = task
            return state.cancelled
        }
        if shouldCancel { task.cancel() }
    }

    func cancel() {
        let task = state.withLock { state -> Task<Void, Never>? in
            state.cancelled = true
            return state.task
        }
        task?.cancel()
    }
}
