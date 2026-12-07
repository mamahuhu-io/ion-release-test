import Testing
@testable import Ghostty

struct TerminalActivityStateTests {
    @Test func lifecycleWinsOverMetadata() {
        var state = TerminalActivityState()
        state.commandStarted()
        state.updateJob(nil)
        #expect(state.isActive)
        state.commandFinished()
        state.updateJob("arbitrary-program")
        #expect(!state.isActive)
    }

    @Test func metadataFallbackDoesNotRequireKnownExecutables() {
        for job in ["arbitrary-program", "env KEY=value tool", "/path/to/wrapper --flag"] {
            var state = TerminalActivityState()
            state.updateJob(job)
            #expect(state.isActive)
            state.updateJob(nil)
            #expect(!state.isActive)
        }
    }

    @Test func unknownTitlesDoNotEndActivity() {
        var state = TerminalActivityState()
        state.commandStarted()
        state.updateTitle("⠋ Session")
        state.updateNestedDepth(1)
        state.updateNestedDepth(0)
        for title in ["Session", "", "正在处理", "Custom name"] {
            state.updateTitle(title)
            #expect(state.isActive)
        }
        state.commandFinished()
        #expect(!state.isActive)
        state.updateTitle("⠙ stale title")
        #expect(!state.isActive)
    }

    @Test func nestedEventsSupportRepeatedTasks() {
        var state = TerminalActivityState()
        state.commandStarted()
        state.updateNestedDepth(2)
        state.updateNestedDepth(1)
        #expect(state.isActive)
        state.updateNestedDepth(0)
        #expect(!state.isActive)
        state.updateTitle("Session")
        #expect(!state.isActive)
        state.updateNestedDepth(1)
        #expect(state.isActive)
    }

    @Test func progressWorksWithoutShellIntegration() {
        var state = TerminalActivityState()
        state.updateProgress(.active)
        #expect(state.isActive)
        state.updateProgress(.idle)
        #expect(!state.isActive)
    }

    @Test func explicitProgressStopClearsTitleEvidence() {
        var state = TerminalActivityState()
        state.commandStarted()
        state.updateTitle("⠋ Session")
        state.updateProgress(.active)
        state.updateProgress(.idle)
        #expect(!state.isActive)
        state.updateTitle("Session")
        #expect(!state.isActive)
        state.updateTitle("⠙ Next task")
        #expect(state.isActive)
    }

    @Test func independentSignalsAndSurfaces() {
        var first = TerminalActivityState()
        var second = TerminalActivityState()
        first.commandStarted()
        first.updateNestedDepth(1)
        first.updateProgress(.idle)
        #expect(first.isActive)
        second.commandStarted()
        second.commandFinished()
        #expect(!second.isActive)
        #expect(first.isActive)
        first.updateNestedDepth(0)
        #expect(!first.isActive)
    }

    @Test func newCommandResetsPreviousTaskSignals() {
        var state = TerminalActivityState()
        state.commandStarted()
        state.updateProgress(.idle)
        #expect(!state.isActive)
        state.commandFinished()
        state.commandStarted()
        #expect(state.isActive)
        #expect(state.progressState == .unknown)
    }

    @Test func unsolicitedProgressRemovalDoesNotStopCommand() {
        var state = TerminalActivityState()
        state.commandStarted()
        state.removeProgress()
        #expect(state.isActive)
        state.updateProgress(.active)
        state.removeProgress()
        #expect(!state.isActive)
    }

    @Test func commandCompletionClearsAllActivity() {
        var state = TerminalActivityState()
        state.commandStarted()
        state.updateTitle("⠋ Task")
        state.updateNestedDepth(1)
        state.updateProgress(.active)
        state.commandFinished()
        state.updateNestedDepth(0)
        #expect(!state.isActive)
    }

    @Test func wordsInSessionNamesAreNotActivitySignals() {
        var state = TerminalActivityState()
        state.updateTitle("planning running thinking working directory")
        #expect(!state.isActive)
    }
}
