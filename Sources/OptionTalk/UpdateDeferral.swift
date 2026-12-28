import Dispatch

@MainActor final class UpdateDeferral {
    typealias SchedulePoll = (@escaping @MainActor @Sendable () -> Void) -> Void

    private let isBusy: () -> Bool
    private let schedulePoll: SchedulePoll
    private var presentations: [() -> Void] = []
    private var terminationReply: ((Bool) -> Void)?
    private var pollScheduled = false
    private var draining = false

    init(isBusy: @escaping () -> Bool, schedulePoll: @escaping SchedulePoll = { poll in
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(100), execute: poll)
    }) {
        self.isBusy = isBusy
        self.schedulePoll = schedulePoll
    }

    func present(_ presentation: @escaping () -> Void) {
        presentations.append(presentation)
        drain()
    }

    func deferTerminationIfNeeded(updating: Bool, reply: @escaping (Bool) -> Void) -> Bool {
        if terminationReply != nil { return true }
        guard updating, isBusy() else { return false }
        terminationReply = reply
        scheduleNextPoll()
        return true
    }

    func discardUpdate() {
        presentations.removeAll()
        finishTermination(allow: false)
    }

    private func drain() {
        guard !draining else { return }
        draining = true
        defer {
            draining = false
            scheduleNextPoll()
        }
        while !isBusy(), !presentations.isEmpty {
            presentations.removeFirst()()
        }
        if !isBusy() { finishTermination(allow: true) }
    }

    private func finishTermination(allow: Bool) {
        let reply = terminationReply
        terminationReply = nil
        reply?(allow)
    }

    private func scheduleNextPoll() {
        guard !pollScheduled, !presentations.isEmpty || terminationReply != nil else { return }
        pollScheduled = true
        schedulePoll { [weak self] in
            guard let self else { return }
            pollScheduled = false
            drain()
        }
    }
}
