@main @MainActor struct DeferralChecks {
    enum Activity: CaseIterable {
        case dictation, pendingInsertion, pronunciation, clipboardRestoration
    }

    @MainActor final class Fixture {
        var activity: Set<Activity> = []
        var effects: [String] = []
        var polls: [@MainActor () -> Void] = []
        lazy var deferral = UpdateDeferral(
            isBusy: { [unowned self] in !activity.isEmpty },
            schedulePoll: { [unowned self] poll in polls.append(poll) }
        )

        func poll() {
            precondition(polls.count == 1, "Expected exactly one scheduled poll")
            polls.removeFirst()()
        }

        func requestTermination(updating: Bool = true) -> Bool {
            deferral.deferTerminationIfNeeded(updating: updating) { [unowned self] allow in
                effects.append(allow ? "relaunch" : "stay")
            }
        }
    }

    static func main() {
        for activity in Activity.allCases {
            let f = Fixture()
            f.activity = [activity]
            f.deferral.present { f.effects.append("update") }
            precondition(f.requestTermination())
            precondition(f.requestTermination())
            f.poll()
            precondition(f.effects.isEmpty, "Interrupted \(activity)")
            f.activity.removeAll()
            f.poll()
            precondition(f.effects == ["update", "relaunch"])
            precondition(f.polls.isEmpty)
        }
        print("PASS: all four activity blockers defer presentation and reply exactly once")

        let overlap = Fixture()
        overlap.activity = [.dictation, .clipboardRestoration]
        precondition(!overlap.requestTermination(updating: false))
        precondition(overlap.requestTermination())
        overlap.activity.remove(.dictation)
        overlap.poll()
        precondition(overlap.effects.isEmpty)
        overlap.activity.removeAll()
        precondition(overlap.requestTermination())
        overlap.poll()
        precondition(overlap.effects == ["relaunch"])
        precondition(!overlap.requestTermination())
        print("PASS: relaunch waits for the final blocker and coalesces repeated quit requests")

        let discard = Fixture()
        discard.activity = [.pendingInsertion]
        precondition(discard.requestTermination())
        discard.deferral.present { discard.effects.append("stale update") }
        discard.deferral.discardUpdate()
        discard.deferral.discardUpdate()
        discard.deferral.present { discard.effects.append("error") }
        precondition(discard.effects == ["stay"])
        discard.activity = []
        discard.poll()
        discard.deferral.present { discard.effects.append("retry") }
        precondition(discard.effects == ["stay", "error", "retry"])
        precondition(discard.polls.isEmpty)
        print("PASS: cancellation denies the pending quit once, drops stale UI, and permits retry")

        let reentrant = Fixture()
        reentrant.activity = [.pronunciation]
        reentrant.deferral.present {
            reentrant.effects.append("offer")
            reentrant.deferral.discardUpdate()
        }
        reentrant.deferral.present { reentrant.effects.append("stale release notes") }
        reentrant.activity = []
        reentrant.poll()
        precondition(reentrant.effects == ["offer"], "Dismissed update presented stale release notes")
        print("PASS: declining an offer drops release notes already queued for it")

        let startedDuringPresentation = Fixture()
        startedDuringPresentation.activity = [.dictation]
        startedDuringPresentation.deferral.present {
            startedDuringPresentation.effects.append("offer")
            startedDuringPresentation.activity = [.clipboardRestoration]
        }
        startedDuringPresentation.deferral.present { startedDuringPresentation.effects.append("install") }
        startedDuringPresentation.activity = []
        startedDuringPresentation.poll()
        precondition(startedDuringPresentation.effects == ["offer"])
        startedDuringPresentation.activity = []
        startedDuringPresentation.poll()
        precondition(startedDuringPresentation.effects == ["offer", "install"])
        print("PASS: new activity between queued callbacks defers the remaining callback")
    }
}
