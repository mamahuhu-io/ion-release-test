import Foundation

/// Per-surface activity inferred from protocol signals, never executable names.
/// Process lifetime and task activity are deliberately separate: an interactive
/// process can remain alive after an explicitly reported task ends.
struct TerminalActivityState {
    enum TaskState {
        case unknown
        case active
        case idle
    }

    private(set) var processRunning = false
    private(set) var hasLifecycleEvents = false
    private(set) var titleState: TaskState = .unknown
    private(set) var progressState: TaskState = .unknown
    private(set) var nestedState: TaskState = .unknown

    var isActive: Bool {
        if nestedState == .active || progressState == .active || titleState == .active {
            return true
        }
        if progressState == .idle || nestedState == .idle { return false }
        // Without task-level signals, report process activity. No terminal can
        // reliably infer whether an arbitrary program is waiting for user input.
        return processRunning
    }

    mutating func commandStarted() {
        hasLifecycleEvents = true
        processRunning = true
        resetTask()
    }

    mutating func commandFinished() {
        hasLifecycleEvents = true
        processRunning = false
        resetTask()
    }

    mutating func updateJob(_ job: String?) {
        // Metadata is a fallback only until this surface receives lifecycle
        // events. Clearing or renaming a job must never override those events.
        guard !hasLifecycleEvents else { return }
        let running = job?.isEmpty == false
        if running != processRunning { resetTask() }
        processRunning = running
    }

    mutating func updateTitle(_ title: String) {
        guard processRunning || !hasLifecycleEvents else { return }
        // Only recognize a visible activity marker, not natural-language words
        // in arbitrary session names. An unrecognized title is not completion.
        if TitleFormatter.activitySpinnerFrames.contains(where: { title.contains($0) }) {
            titleState = .active
        }
    }

    mutating func updateNestedDepth(_ depth: Int) {
        if depth > 0 {
            nestedState = .active
        } else if nestedState == .active {
            nestedState = .idle
        }
    }

    mutating func updateProgress(_ state: TaskState) {
        progressState = state
        // An explicit task stop supersedes older title evidence. Subsequent
        // activity markers can start a new task, even in the same process.
        if state == .idle { titleState = .unknown }
    }

    mutating func removeProgress() {
        // A terminal reset also emits remove, even without a prior report.
        guard progressState != .unknown else { return }
        updateProgress(.idle)
    }

    private mutating func resetTask() {
        titleState = .unknown
        progressState = .unknown
        nestedState = .unknown
    }
}
