import Testing
import Foundation

@Suite("HookScripts")
struct HookScriptTests {

    // MARK: - hook-stop.sh — wait-reason classification

    @Suite("hook-stop: done cases")
    struct StopDone {
        @Test("done — completion phrases", arguments: [
            "Done! I've applied all the changes.",
            "Finished updating the config files.",
            "All set! The tests are passing.",
            "Everything's ready for deployment.",
            "Changes applied to all three files.",
            "I've updated the README with the new instructions.",
            "",
        ])
        func doneMessages(message: String) throws {
            let h = try HookTestHelper()
            let r = try h.runHook("hook-stop.sh", input: ["last_assistant_message": message])
            #expect(r.status?["waitReason"] as? String == "done")
            #expect(r.status?["status"] as? String == "waiting")
        }

        @Test("question — filler preamble with blank line before question")
        func fillerWithBlankLineBeforeQuestion() throws {
            let h = try HookTestHelper()
            let msg = """
            Good. Last question:

            **Should the notification (ntfy) also be deferred until all children complete?**

            Options:

            - **A) Yes, defer notifications too** — consistent with the sound decision.
            - **B) No, notify immediately** — the parent is available for input.

            I'd recommend **A** — same reasoning as sound. Consistency matters here.
            """
            let r = try h.runHook("hook-stop.sh", input: ["last_assistant_message": msg])
            #expect(r.status?["waitReason"] as? String == "question")
            let lastMsg = r.status?["lastMessage"] as? String ?? ""
            #expect(lastMsg.contains("notification") || lastMsg.contains("deferred"))
        }

        @Test("done — completion in head overrides trailing question")
        func doneOverridesQuestion() throws {
            let h = try HookTestHelper()
            let msg = "Done with the refactor.\n\nShall I do anything else?"
            let r = try h.runHook("hook-stop.sh", input: ["last_assistant_message": msg])
            #expect(r.status?["waitReason"] as? String == "done")
        }

        @Test("done — question beyond tail's 500 chars")
        func questionBeyondTail() throws {
            let h = try HookTestHelper()
            let msg = "Should I proceed?\n" + String(repeating: "x", count: 600)
            let r = try h.runHook("hook-stop.sh", input: ["last_assistant_message": msg])
            #expect(r.status?["waitReason"] as? String == "done")
        }

        @Test("done — completion phrase on line 3, outside head")
        func completionOutsideHead() throws {
            let h = try HookTestHelper()
            let msg = "Line1\nLine2\nCompleted the task."
            let r = try h.runHook("hook-stop.sh", input: ["last_assistant_message": msg])
            #expect(r.status?["waitReason"] as? String == "done")
        }
    }

    @Suite("hook-stop: question — trailing ?")
    struct StopQuestionMark {
        @Test("question — trailing question mark", arguments: [
            "Should I fix the tests?",
            "Should I fix them?**",
            "Want me to update `config.json`?",
            "Should I proceed?  \n",
        ])
        func trailingQuestionMark(message: String) throws {
            let h = try HookTestHelper()
            let r = try h.runHook("hook-stop.sh", input: ["last_assistant_message": message])
            #expect(r.status?["waitReason"] as? String == "question")
            #expect(r.status?["status"] as? String == "waiting")
        }
    }

    @Suite("hook-stop: question — conversational phrases")
    struct StopQuestionPhrase {
        @Test("question — conversational phrases", arguments: [
            "I can add error handling. Shall I proceed.",
            "There are two options. Should I go with A.",
            "Would you like me to implement it.",
            "Sound good.",
            "Let me know which you prefer.",
            "What do you think.",
            "Next question: what version should we use.",
            "You can give it a try now.",
            "Try running the tests to verify.",
            "Try it and see if that fixes it.",
            "Try again with the updated config.",
            "Try that and let me know.",
            "Take a look at the output.",
            "You can test it by running make.",
            "Run it to confirm the fix works.",
            "Check if the build passes now.",
            "Check whether the migration succeeded.",
            "Check that the tests pass.",
        ])
        func conversationalPhrases(message: String) throws {
            let h = try HookTestHelper()
            let r = try h.runHook("hook-stop.sh", input: ["last_assistant_message": message])
            #expect(r.status?["waitReason"] as? String == "question")
        }
    }

    @Suite("hook-stop: first-sentence extraction")
    struct StopFirstSentence {
        @Test("extracts first sentence before period")
        func firstSentence() throws {
            let h = try HookTestHelper()
            let r = try h.runHook("hook-stop.sh", input: ["last_assistant_message": "I fixed the bug. Here are the details."])
            #expect(r.status?["lastMessage"] as? String == "I fixed the bug")
        }

        @Test("truncates long message to 200 chars")
        func truncatesLong() throws {
            let h = try HookTestHelper()
            let longMsg = String(repeating: "a", count: 250)
            let r = try h.runHook("hook-stop.sh", input: ["last_assistant_message": longMsg])
            let msg = r.status?["lastMessage"] as? String ?? ""
            #expect(msg.count <= 200)
        }
    }

    @Suite("hook-stop: rawLastMessage")
    struct StopRawLastMessage {
        @Test("rawLastMessage is present in hook-stop output")
        func rawLastMessagePresent() throws {
            let h = try HookTestHelper()
            let msg = "I've finished implementing the feature. Everything is working now."
            let r = try h.runHook("hook-stop.sh", input: ["last_assistant_message": msg])
            #expect(r.status?["rawLastMessage"] as? String == msg)
        }

        @Test("rawLastMessage is null when message is empty")
        func rawLastMessageNull() throws {
            let h = try HookTestHelper()
            let r = try h.runHook("hook-stop.sh", input: ["last_assistant_message": ""])
            #expect(r.status?["rawLastMessage"] is NSNull)
        }

        @Test("rawLastMessage is truncated to 12000 characters, not bytes")
        func rawLastMessageTruncated() throws {
            let h = try HookTestHelper()
            let longMsg = String(repeating: "é", count: 13000)
            let r = try h.runHook("hook-stop.sh", input: ["last_assistant_message": longMsg])
            let raw = r.status?["rawLastMessage"] as? String ?? ""
            #expect(raw.count == 12000)
        }
    }

    @Suite("hook-stop: metadata")
    struct StopMetadata {
        @Test("sets status to waiting and updatedAt is recent")
        func statusAndTimestamp() throws {
            let h = try HookTestHelper()
            let before = Date().timeIntervalSince1970 * 1000
            let r = try h.runHook("hook-stop.sh", input: ["last_assistant_message": "Done."])
            let ts = r.status?["updatedAt"] as? Double ?? 0
            #expect(r.status?["status"] as? String == "waiting")
            #expect(ts >= before - 2000)
        }
    }

    // MARK: - hook-session-start.sh

    @Suite("hook-session-start")
    struct SessionStart {
        @Test("creates status file with correct fields")
        func createsStatusFile() throws {
            let h = try HookTestHelper()
            let r = try h.runHook("hook-session-start.sh", input: [
                "cwd": "/tmp/project",
                "agent_type": "code",
            ])
            #expect(r.status?["sessionId"] as? String == "test-session")
            #expect(r.status?["cwd"] as? String == "/tmp/project")
            #expect(r.status?["agentType"] as? String == "code")
            #expect(r.status?["status"] as? String == "starting")
            let pid = r.status?["pid"] as? Int ?? 0
            #expect(pid > 0)
        }

        @Test("compact source keeps the existing status file")
        func compactKeepsStatusFile() throws {
            let h = try HookTestHelper()
            var existing = makeStatus(status: "compacting")
            existing["lastMessage"] = "kept"
            let r = try h.runHook("hook-session-start.sh", input: ["source": "compact"], existingStatus: existing)
            #expect(r.status?["status"] as? String == "compacting")
            #expect(r.status?["lastMessage"] as? String == "kept")
        }

        @Test("compact source creates the status file when it is missing")
        func compactCreatesMissingFile() throws {
            let h = try HookTestHelper()
            let r = try h.runHook("hook-session-start.sh", input: ["source": "compact"])
            #expect(r.status?["status"] as? String == "starting")
        }

        @Test("null cwd and agentType when omitted")
        func nullOptionalFields() throws {
            let h = try HookTestHelper()
            let r = try h.runHook("hook-session-start.sh", input: [:])
            #expect(r.status?["cwd"] is NSNull)
            #expect(r.status?["agentType"] is NSNull)
        }

        @Test("cmux fields populated from env vars")
        func cmuxFieldsFromEnv() throws {
            let h = try HookTestHelper()
            let r = try h.runHook("hook-session-start.sh", input: [:], environment: [
                "CMUX_WORKSPACE_ID": "ws-123",
                "CMUX_SURFACE_ID": "sf-456",
                "CMUX_SOCKET_PATH": "/tmp/cmux.sock",
            ])
            #expect(r.status?["cmuxWorkspace"] as? String == "ws-123")
            #expect(r.status?["cmuxSurface"] as? String == "sf-456")
            #expect(r.status?["cmuxSocketPath"] as? String == "/tmp/cmux.sock")
        }

        @Test("cmux fields null when env vars unset")
        func cmuxFieldsNull() throws {
            let h = try HookTestHelper()
            let r = try h.runHook("hook-session-start.sh", input: [:])
            #expect(r.status?["cmuxWorkspace"] is NSNull)
            #expect(r.status?["cmuxSurface"] is NSNull)
            #expect(r.status?["cmuxSocketPath"] is NSNull)
        }

        @Test("superset fields populated from env vars")
        func supersetFieldsFromEnv() throws {
            let h = try HookTestHelper()
            let r = try h.runHook("hook-session-start.sh", input: [:], environment: [
                "SUPERSET_WORKSPACE_ID": "ws-7d22",
                "SUPERSET_TERMINAL_ID": "term-abc-1",
            ])
            #expect(r.status?["supersetWorkspace"] as? String == "ws-7d22")
            #expect(r.status?["supersetTerminal"] as? String == "term-abc-1")
        }

        @Test("superset fields null when env vars unset")
        func supersetFieldsNull() throws {
            let h = try HookTestHelper()
            let r = try h.runHook("hook-session-start.sh", input: [:])
            #expect(r.status?["supersetWorkspace"] is NSNull)
            #expect(r.status?["supersetTerminal"] is NSNull)
        }
    }

    // MARK: - hook-pre-tool.sh

    @Suite("hook-pre-tool")
    struct PreTool {
        @Test("records lastToolUse with tool name and extracted input")
        func toolNameAndInput() throws {
            let h = try HookTestHelper()
            let r = try h.runHook("hook-pre-tool.sh", input: [
                "tool_name": "Read",
                "tool_input": ["file_path": "/tmp/some_file.txt"],
            ], existingStatus: makeWorkingStatus())
            #expect(r.status?["lastToolUse"] as? String == "Read: some_file.txt")
            #expect(r.status?["status"] as? String == "working")
            #expect(r.status?["waitReason"] is NSNull)
        }

        @Test("truncates long bash command at 80 chars")
        func truncatesInput() throws {
            let h = try HookTestHelper()
            let longCmd = String(repeating: "z", count: 120)
            let r = try h.runHook("hook-pre-tool.sh", input: [
                "tool_name": "Bash",
                "tool_input": ["command": longCmd],
            ], existingStatus: makeWorkingStatus())
            let toolUse = r.status?["lastToolUse"] as? String ?? ""
            // "Bash: " is 6 chars, command truncated to 80
            #expect(toolUse.count <= 86)
        }

        @Test("empty input omits colon")
        func emptyInputOmitsColon() throws {
            let h = try HookTestHelper()
            let r = try h.runHook("hook-pre-tool.sh", input: [
                "tool_name": "Bash",
            ], existingStatus: makeWorkingStatus())
            #expect(r.status?["lastToolUse"] as? String == "Bash")
        }

        @Test("does NOT overwrite a pending non-exempt permission")
        func preservesPermission() throws {
            let h = try HookTestHelper()
            var existing = makeStatus(status: "permission")
            existing["permissionTool"] = "Bash"
            existing["permissionKey"] = "any-key"
            let r = try h.runHook("hook-pre-tool.sh", input: [
                "tool_name": "Read",
                "tool_input": ["file_path": "/tmp/foo.txt"],
            ], existingStatus: existing)
            #expect(r.status?["status"] as? String == "permission")
        }

        @Test("clears stale AskUserQuestion permission when a later tool runs")
        func clearsAskUserQuestionPermission() throws {
            // AskUserQuestion blocks the turn; if any tool is now firing, it was
            // answered. PostToolUse can't self-clear it (answers-injected key
            // mismatch), so the next tool's PreToolUse must.
            let h = try HookTestHelper()
            var existing = makeStatus(status: "permission")
            existing["permissionTool"] = "AskUserQuestion"
            existing["permissionKey"] = "questions-only-key"
            let r = try h.runHook("hook-pre-tool.sh", input: [
                "tool_name": "Read",
                "tool_input": ["file_path": "/tmp/foo.txt"],
            ], existingStatus: existing)
            #expect(r.status?["status"] as? String == "working")
        }

        // Rows: a real user turn, then the assistant reasons, runs a tool, and
        // only then asks. The tool_result between them is a `user` row — the
        // recovery must step over it, not stop there.
        private func transcript(in helper: HookTestHelper, rows: [String]) throws -> String {
            let url = helper.tempHome.appendingPathComponent("transcript-\(UUID().uuidString).jsonl")
            try rows.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
            return url.path
        }

        private func userTurn(_ text: String) -> String {
            #"{"type":"user","message":{"content":"\#(text)"}}"#
        }
        private func assistantText(_ text: String) -> String {
            #"{"type":"assistant","message":{"content":[{"type":"text","text":"\#(text)"}]}}"#
        }
        private func assistantToolUse(_ name: String) -> String {
            #"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"\#(name)","input":{}}]}}"#
        }
        private func toolResult(_ text: String) -> String {
            #"{"type":"user","message":{"content":[{"type":"tool_result","content":"\#(text)"}]}}"#
        }

        @Test("AskUserQuestion recovers reasoning across intervening tool calls")
        func recoversContextAcrossToolCalls() throws {
            let h = try HookTestHelper()
            let path = try transcript(in: h, rows: [
                userTurn("Review PR 321."),
                assistantText("The polling cap is a correct fix, but the action it prescribes is ambiguous."),
                assistantToolUse("Bash"),
                toolResult("diff output"),
                assistantText("Confirmed - line 140 exists as quoted. One finding this round."),
                assistantToolUse("AskUserQuestion"),
            ])
            let r = try h.runHook("hook-pre-tool.sh", input: [
                "tool_name": "AskUserQuestion",
                "tool_input": ["questions": [["question": "Post this finding as a PR comment?", "header": "Inline comment", "options": [["label": "Post it"]]]]],
                "transcript_path": path,
            ], existingStatus: makeWorkingStatus())
            let raw = r.status?["rawLastMessage"] as? String ?? ""
            // Both paragraphs of the turn survive, in order.
            #expect(raw.contains("The polling cap is a correct fix"))
            #expect(raw.contains("Confirmed - line 140 exists"))
            // The summary comes from the paragraph closest to the question.
            #expect((r.status?["lastMessage"] as? String ?? "").contains("Confirmed - line 140 exists"))
        }

        @Test("recovery stops at the previous user turn")
        func recoveryStopsAtUserTurn() throws {
            let h = try HookTestHelper()
            let path = try transcript(in: h, rows: [
                userTurn("First task."),
                assistantText("Text from an earlier turn that must not leak."),
                userTurn("Second task."),
                assistantText("Reasoning for the question."),
                assistantToolUse("AskUserQuestion"),
            ])
            let r = try h.runHook("hook-pre-tool.sh", input: [
                "tool_name": "AskUserQuestion",
                "tool_input": ["questions": [["question": "Which one?", "options": [["label": "A"]]]]],
                "transcript_path": path,
            ], existingStatus: makeWorkingStatus())
            let raw = r.status?["rawLastMessage"] as? String ?? ""
            #expect(raw.contains("Reasoning for the question."))
            #expect(!raw.contains("must not leak"))
        }

        @Test("no recoverable text leaves lastMessage null")
        func noRecoverableTextLeavesNull() throws {
            let h = try HookTestHelper()
            let path = try transcript(in: h, rows: [
                userTurn("Go."),
                assistantToolUse("AskUserQuestion"),
            ])
            let r = try h.runHook("hook-pre-tool.sh", input: [
                "tool_name": "AskUserQuestion",
                "tool_input": ["questions": [["question": "Which one?", "options": [["label": "A"]]]]],
                "transcript_path": path,
            ], existingStatus: makeWorkingStatus())
            #expect(r.status?["lastMessage"] is NSNull)
            #expect(r.status?["rawLastMessage"] is NSNull)
        }

        @Test("transitions waiting to working (plan execution resumes)")
        func transitionsWaitingToWorking() throws {
            let h = try HookTestHelper()
            var existing = makeStatus(status: "waiting")
            let r = try h.runHook("hook-pre-tool.sh", input: [
                "tool_name": "Read",
                "tool_input": ["file_path": "/tmp/foo.txt"],
            ], existingStatus: existing)
            #expect(r.status?["status"] as? String == "working")
        }

        @Test("persistent Monitor sets monitorActive with a 4h ceiling expiry")
        func persistentMonitorSetsMonitorActive() throws {
            let h = try HookTestHelper()
            let before = Int64(Date().timeIntervalSince1970 * 1000)
            let r = try h.runHook("hook-pre-tool.sh", input: [
                "tool_name": "Monitor",
                "tool_input": ["command": "tail -f log", "persistent": true],
            ], existingStatus: makeWorkingStatus())
            #expect(r.status?["monitorActive"] as? Bool == true)
            // No timeout_ms was given, but a persistent Monitor still gets a hard ceiling
            // so a forgotten TaskStop can't hide a session forever.
            let ceilingMs: Int64 = 4 * 60 * 60 * 1000
            let expiresAt = try #require(r.status?["monitorExpiresAt"] as? Int64 ?? (r.status?["monitorExpiresAt"] as? Int).map(Int64.init))
            #expect(expiresAt >= before + ceilingMs)
            #expect(expiresAt <= before + ceilingMs + 5000) // generous slack for test runtime

            // A later, unrelated tool call must not clear the flag — this is
            // exactly the case that was silently dropped when the app tried to
            // catch "Monitor" as a transient lastToolUse value instead.
            let r2 = try h.runHook("hook-pre-tool.sh", input: [
                "tool_name": "Edit",
                "tool_input": ["file_path": "/tmp/foo.swift"],
            ], existingStatus: r.status!)
            #expect(r2.status?["monitorActive"] as? Bool == true)
            #expect(r2.status?["lastToolUse"] as? String == "Edit: foo.swift")
        }

        @Test("non-persistent Monitor sets monitorActive with an expiry from timeout_ms")
        func nonPersistentMonitorSetsExpiry() throws {
            let h = try HookTestHelper()
            let before = Int64(Date().timeIntervalSince1970 * 1000)
            let r = try h.runHook("hook-pre-tool.sh", input: [
                "tool_name": "Monitor",
                "tool_input": ["command": "until grep -q Ready log; do sleep 1; done", "timeout_ms": 60000],
            ], existingStatus: makeWorkingStatus())
            #expect(r.status?["monitorActive"] as? Bool == true)
            let expiresAt = try #require(r.status?["monitorExpiresAt"] as? Int64 ?? (r.status?["monitorExpiresAt"] as? Int).map(Int64.init))
            #expect(expiresAt >= before + 60000)
            #expect(expiresAt <= before + 60000 + 5000) // generous slack for test runtime
        }

        @Test("non-persistent Monitor without timeout_ms defaults to 300000ms")
        func nonPersistentMonitorDefaultsTimeout() throws {
            let h = try HookTestHelper()
            let before = Int64(Date().timeIntervalSince1970 * 1000)
            let r = try h.runHook("hook-pre-tool.sh", input: [
                "tool_name": "Monitor",
                "tool_input": ["command": "tail -f log"],
            ], existingStatus: makeWorkingStatus())
            let expiresAt = try #require(r.status?["monitorExpiresAt"] as? Int64 ?? (r.status?["monitorExpiresAt"] as? Int).map(Int64.init))
            #expect(expiresAt >= before + 300000)
        }

        @Test("ScheduleWakeup records a due time that survives later tool calls")
        func scheduleWakeupSetsDueTime() throws {
            let h = try HookTestHelper()
            let before = Int64(Date().timeIntervalSince1970 * 1000)
            let r = try h.runHook("hook-pre-tool.sh", input: [
                "tool_name": "ScheduleWakeup",
                "tool_input": ["delaySeconds": 1200, "reason": "next inbox tick", "noop": true],
            ], existingStatus: makeWorkingStatus())
            let dueAt = try #require(r.status?["scheduledWakeupAt"] as? Int64 ?? (r.status?["scheduledWakeupAt"] as? Int).map(Int64.init))
            #expect(dueAt >= before + 1_200_000)
            #expect(dueAt <= before + 1_200_000 + 5000)

            // The whole point: the rest of the turn must not erase it.
            let r2 = try h.runHook("hook-pre-tool.sh", input: [
                "tool_name": "Bash",
                "tool_input": ["command": "gh pr list"],
            ], existingStatus: r.status!)
            let stillDue = try #require(r2.status?["scheduledWakeupAt"] as? Int64 ?? (r2.status?["scheduledWakeupAt"] as? Int).map(Int64.init))
            #expect(stillDue == dueAt)
        }

        @Test("ScheduleWakeup stop:true clears the due time")
        func scheduleWakeupStopClears() throws {
            let h = try HookTestHelper()
            var existing = makeWorkingStatus()
            existing["scheduledWakeupAt"] = 9999999999999
            let r = try h.runHook("hook-pre-tool.sh", input: [
                "tool_name": "ScheduleWakeup",
                "tool_input": ["stop": true],
            ], existingStatus: existing)
            #expect(r.status?["scheduledWakeupAt"] == nil || r.status?["scheduledWakeupAt"] is NSNull)
        }

        @Test("ScheduleWakeup clamps delaySeconds to the runtime's own range")
        func scheduleWakeupClampsDelay() throws {
            let h = try HookTestHelper()
            let before = Int64(Date().timeIntervalSince1970 * 1000)
            let tooBig = try h.runHook("hook-pre-tool.sh", input: [
                "tool_name": "ScheduleWakeup",
                "tool_input": ["delaySeconds": 999999],
            ], existingStatus: makeWorkingStatus())
            let cappedAt = try #require(tooBig.status?["scheduledWakeupAt"] as? Int64 ?? (tooBig.status?["scheduledWakeupAt"] as? Int).map(Int64.init))
            #expect(cappedAt <= before + 3_600_000 + 5000)

            let tooSmall = try h.runHook("hook-pre-tool.sh", input: [
                "tool_name": "ScheduleWakeup",
                "tool_input": ["delaySeconds": 1],
            ], existingStatus: makeWorkingStatus())
            let flooredAt = try #require(tooSmall.status?["scheduledWakeupAt"] as? Int64 ?? (tooSmall.status?["scheduledWakeupAt"] as? Int).map(Int64.init))
            #expect(flooredAt >= before + 60_000)
        }

        @Test("TaskStop clears monitorActive and monitorExpiresAt")
        func taskStopClearsMonitorActive() throws {
            let h = try HookTestHelper()
            var existing = makeWorkingStatus()
            existing["monitorActive"] = true
            existing["monitorExpiresAt"] = 9999999999999
            let r = try h.runHook("hook-pre-tool.sh", input: [
                "tool_name": "TaskStop",
                "tool_input": ["task_id": "abc"],
            ], existingStatus: existing)
            #expect(r.status?["monitorActive"] as? Bool == false)
            #expect(r.status?["monitorExpiresAt"] == nil || r.status?["monitorExpiresAt"] is NSNull)
        }
    }

    // MARK: - hook-pre-tool.sh — JSON tool_input formatting

    @Suite("hook-pre-tool: JSON tool_input")
    struct PreToolJSON {
        @Test("Bash with command field extracts command")
        func bashCommand() throws {
            let h = try HookTestHelper()
            let r = try h.runHook("hook-pre-tool.sh", input: [
                "tool_name": "Bash",
                "tool_input": ["command": "swift test"],
            ], existingStatus: makeWorkingStatus())
            #expect(r.status?["lastToolUse"] as? String == "Bash: swift test")
        }

        @Test("Edit with file_path extracts basename")
        func editFilePath() throws {
            let h = try HookTestHelper()
            let r = try h.runHook("hook-pre-tool.sh", input: [
                "tool_name": "Edit",
                "tool_input": ["file_path": "/Users/kent/project/Sources/Lib/Models/Agent.swift", "old_string": "foo", "new_string": "bar"],
            ], existingStatus: makeWorkingStatus())
            #expect(r.status?["lastToolUse"] as? String == "Edit: Agent.swift")
        }

        @Test("Read with file_path extracts basename")
        func readFilePath() throws {
            let h = try HookTestHelper()
            let r = try h.runHook("hook-pre-tool.sh", input: [
                "tool_name": "Read",
                "tool_input": ["file_path": "/tmp/foo/bar.txt"],
            ], existingStatus: makeWorkingStatus())
            #expect(r.status?["lastToolUse"] as? String == "Read: bar.txt")
        }

        @Test("Write with file_path extracts basename")
        func writeFilePath() throws {
            let h = try HookTestHelper()
            let r = try h.runHook("hook-pre-tool.sh", input: [
                "tool_name": "Write",
                "tool_input": ["file_path": "/tmp/output.json", "content": "{}"],
            ], existingStatus: makeWorkingStatus())
            #expect(r.status?["lastToolUse"] as? String == "Write: output.json")
        }

        @Test("Grep with pattern field extracts pattern")
        func grepPattern() throws {
            let h = try HookTestHelper()
            let r = try h.runHook("hook-pre-tool.sh", input: [
                "tool_name": "Grep",
                "tool_input": ["pattern": "formatMcpToolName", "path": "/tmp"],
            ], existingStatus: makeWorkingStatus())
            #expect(r.status?["lastToolUse"] as? String == "Grep: formatMcpToolName")
        }

        @Test("Glob with pattern field extracts pattern")
        func globPattern() throws {
            let h = try HookTestHelper()
            let r = try h.runHook("hook-pre-tool.sh", input: [
                "tool_name": "Glob",
                "tool_input": ["pattern": "**/*.swift"],
            ], existingStatus: makeWorkingStatus())
            #expect(r.status?["lastToolUse"] as? String == "Glob: **/*.swift")
        }

        @Test("Agent with description field extracts description")
        func agentDescription() throws {
            let h = try HookTestHelper()
            let r = try h.runHook("hook-pre-tool.sh", input: [
                "tool_name": "Agent",
                "tool_input": ["description": "Explore codebase", "prompt": "find all tests"],
            ], existingStatus: makeWorkingStatus())
            #expect(r.status?["lastToolUse"] as? String == "Agent: Explore codebase")
        }

        @Test("Unknown tool falls back to stringified JSON")
        func unknownToolFallback() throws {
            let h = try HookTestHelper()
            let r = try h.runHook("hook-pre-tool.sh", input: [
                "tool_name": "CustomTool",
                "tool_input": ["key": "value"],
            ], existingStatus: makeWorkingStatus())
            let toolUse = r.status?["lastToolUse"] as? String ?? ""
            #expect(toolUse.hasPrefix("CustomTool: "))
            #expect(toolUse.contains("key"))
        }

        @Test("String tool_input still works (backward compat)")
        func stringToolInput() throws {
            let h = try HookTestHelper()
            let r = try h.runHook("hook-pre-tool.sh", input: [
                "tool_name": "Read",
                "tool_input": "some file content",
            ], existingStatus: makeWorkingStatus())
            #expect(r.status?["lastToolUse"] as? String == "Read: some file content")
        }
    }

    // MARK: - hook-permission.sh

    @Suite("hook-permission")
    struct Permission {
        @Test("sets status to permission and records lastToolUse")
        func setsPermission() throws {
            let h = try HookTestHelper()
            let r = try h.runHook("hook-permission.sh", input: [
                "tool_name": "Bash",
                "tool_input": ["command": "rm -rf /"],
            ], existingStatus: makeWorkingStatus())
            #expect(r.status?["status"] as? String == "permission")
            #expect(r.status?["lastToolUse"] as? String == "Bash: rm -rf /")
        }

        @Test("subagent permission updates parent's lastToolUse")
        func subagentPermissionUpdatesParent() throws {
            let h = try HookTestHelper()
            // Set up parent with an old ExitPlanMode permission
            let parentStatus: [String: Any] = [
                "sessionId": "parent-sess",
                "pid": 99999,
                "status": "permission",
                "lastToolUse": "ExitPlanMode: {\"allowedPrompts\":[]}",
                "permissionKey": "old-key",
                "lastMessage": NSNull(),
                "waitReason": NSNull(),
                "cwd": NSNull(),
                "agentType": NSNull(),
                "tty": NSNull(),
                "cmuxWorkspace": NSNull(),
                "cmuxSurface": NSNull(),
                "cmuxSocketPath": NSNull(),
                "createdAt": 1000000,
                "updatedAt": 1000000,
            ]
            let parentFile = h.statusDir.appendingPathComponent("parent-sess.json")
            let parentData = try JSONSerialization.data(withJSONObject: parentStatus)
            try parentData.write(to: parentFile)

            // Create subagent status file
            try h.runSubagentHook("hook-subagent-start.sh",
                sessionId: "parent-sess", subagentId: "sub-agent-1",
                input: ["cwd": "/tmp", "agent_type": "general-purpose"])

            // Fire permission request for the subagent's WebFetch tool
            try h.runSubagentHook("hook-permission.sh",
                sessionId: "parent-sess", subagentId: "sub-agent-1",
                input: [
                    "tool_name": "WebFetch",
                    "tool_input": ["url": "https://example.com"],
                ])

            // Read the parent's status file — it should now reflect the subagent's permission
            let updatedParentData = try Data(contentsOf: parentFile)
            let updatedParent = try JSONSerialization.jsonObject(with: updatedParentData) as? [String: Any]
            #expect(updatedParent?["lastToolUse"] as? String == "WebFetch: https://example.com")
            #expect(updatedParent?["permissionKey"] as? String != "old-key")
        }

        @Test("clears a stale monitorActive flag — a permission request means the developer is engaged")
        func clearsMonitorActive() throws {
            let h = try HookTestHelper()
            var existing = makeWorkingStatus()
            existing["monitorActive"] = true
            existing["monitorExpiresAt"] = 9999999999999
            let r = try h.runHook("hook-permission.sh", input: [
                "tool_name": "Bash",
                "tool_input": ["command": "rm -rf /"],
            ], existingStatus: existing)
            #expect(r.status?["monitorActive"] as? Bool == false)
            #expect(r.status?["monitorExpiresAt"] == nil || r.status?["monitorExpiresAt"] is NSNull)
        }

        @Test("permission with Edit extracts basename")
        func permissionEdit() throws {
            let h = try HookTestHelper()
            let r = try h.runHook("hook-permission.sh", input: [
                "tool_name": "Edit",
                "tool_input": ["file_path": "/Users/kent/project/main.swift"],
            ], existingStatus: makeWorkingStatus())
            #expect(r.status?["lastToolUse"] as? String == "Edit: main.swift")
        }

        @Test("new permission request with different key advances statusChangedAt")
        func newPermissionKeyAdvancesStatusChangedAt() throws {
            let h = try HookTestHelper()
            var existing = makeStatus(status: "permission")
            existing["permissionKey"] = "old-key"
            existing["statusChangedAt"] = 1000000
            let r = try h.runHook("hook-permission.sh", input: [
                "tool_name": "AskUserQuestion",
                "tool_input": ["questions": [["question": "New question?"]]],
            ], existingStatus: existing)
            #expect(r.status?["status"] as? String == "permission")
            let changedAt = r.status?["statusChangedAt"] as? Int
            #expect(changedAt != nil && changedAt! > 1000000)
        }
    }

    // MARK: - hook-post-tool-failure.sh

    @Suite("hook-post-tool-failure")
    struct PostToolFailure {
        @Test("interrupt sets toolFailure to interrupt")
        func interrupt() throws {
            let h = try HookTestHelper()
            let r = try h.runHook("hook-post-tool-failure.sh", input: [
                "is_interrupt": true,
            ], existingStatus: makeWorkingStatus())
            #expect(r.status?["toolFailure"] as? String == "interrupt")
        }

        @Test("non-interrupt sets toolFailure to error")
        func error() throws {
            let h = try HookTestHelper()
            let r = try h.runHook("hook-post-tool-failure.sh", input: [
                "is_interrupt": false,
            ], existingStatus: makeWorkingStatus())
            #expect(r.status?["toolFailure"] as? String == "error")
        }
    }

    // MARK: - hook-subagent-start.sh

    @Suite("hook-subagent-start")
    struct SubagentStart {
        @Test("creates subagent file with parentSessionId and pid 0")
        func createsSubagentFile() throws {
            let h = try HookTestHelper()
            let r = try h.runSubagentHook("hook-subagent-start.sh",
                sessionId: "parent-sess",
                subagentId: "sub-123",
                input: ["cwd": "/tmp", "agent_type": "task"])
            #expect(r.status?["parentSessionId"] as? String == "parent-sess")
            #expect(r.status?["pid"] as? Int == 0)
            #expect(r.status?["status"] as? String == "starting")
            #expect(r.status?["sessionId"] as? String == "sub-123")
        }

        @Test("exits silently when agent_id is empty")
        func exitsSilently() throws {
            let h = try HookTestHelper()
            let r = try h.runSubagentHook("hook-subagent-start.sh",
                sessionId: "parent-sess",
                subagentId: "",
                input: ["agent_id": ""])
            #expect(r.exitCode == 0)
            // No file should be created for empty agent_id — check the specific empty-named file
            let emptyFile = h.statusDir.appendingPathComponent(".json")
            #expect(!FileManager.default.fileExists(atPath: emptyFile.path))
        }
    }

    // MARK: - hook-subagent-stop.sh / hook-session-end.sh

    @Suite("hook-subagent-stop")
    struct SubagentStop {
        @Test("deletes the subagent status file")
        func deletesFile() throws {
            let h = try HookTestHelper()
            // Create the file first
            try h.runSubagentHook("hook-subagent-start.sh",
                sessionId: "parent", subagentId: "sub-del")
            // Now stop it
            let r = try h.runSubagentHook("hook-subagent-stop.sh",
                sessionId: "parent", subagentId: "sub-del")
            #expect(r.exitCode == 0)
            #expect(!r.statusFileExists)
        }
    }

    @Suite("hook-session-end")
    struct SessionEnd {
        @Test("deletes the status file")
        func deletesFile() throws {
            let h = try HookTestHelper()
            try h.runHook("hook-session-start.sh", input: [:])
            let r = try h.runHook("hook-session-end.sh", input: [:])
            #expect(r.exitCode == 0)
            #expect(!r.statusFileExists)
        }
    }

    // MARK: - hook-notification.sh

    @Suite("hook-notification")
    struct Notification {
        @Test("does NOT overwrite permission status")
        func preservesPermission() throws {
            let h = try HookTestHelper()
            let existing = makeStatus(status: "permission")
            let r = try h.runHook("hook-notification.sh", input: [:], existingStatus: existing)
            #expect(r.status?["status"] as? String == "permission")
        }

        @Test("does NOT overwrite waiting status")
        func preservesWaiting() throws {
            let h = try HookTestHelper()
            let existing = makeStatus(status: "waiting")
            let r = try h.runHook("hook-notification.sh", input: [:], existingStatus: existing)
            #expect(r.status?["status"] as? String == "waiting")
        }

        @Test("permission_prompt does NOT set parent to permission (subagent owns that)")
        func permissionPromptIgnored() throws {
            let h = try HookTestHelper()
            let existing = makeStatus(status: "working")
            let r = try h.runHook("hook-notification.sh", input: [
                "notification_type": "permission_prompt",
                "message": "Claude needs your permission to use Bash",
            ], existingStatus: existing)
            // Parent must stay working — PermissionRequest hook handles the subagent file
            #expect(r.status?["status"] as? String == "working")
        }

        @Test("overwrites starting status")
        func overwritesStarting() throws {
            let h = try HookTestHelper()
            let existing = makeStatus(status: "starting")
            let r = try h.runHook("hook-notification.sh", input: [:], existingStatus: existing)
            #expect(r.status?["status"] as? String == "working")
        }

        @Test("overwrites working status")
        func overwritesWorking() throws {
            let h = try HookTestHelper()
            let existing = makeStatus(status: "working")
            let r = try h.runHook("hook-notification.sh", input: [:], existingStatus: existing)
            #expect(r.status?["status"] as? String == "working")
        }
    }

    // MARK: - hook-user-prompt.sh

    @Suite("hook-user-prompt")
    struct UserPrompt {
        @Test("sets working and clears lastMessage, waitReason, toolFailure")
        func clearsFields() throws {
            let h = try HookTestHelper()
            let existing: [String: Any] = [
                "sessionId": "test-session",
                "pid": 99999,
                "status": "waiting",
                "lastMessage": "old message",
                "waitReason": "question",
                "toolFailure": "error",
                "lastToolUse": NSNull(),
                "cwd": NSNull(),
                "agentType": NSNull(),
                "tty": NSNull(),
                "cmuxWorkspace": NSNull(),
                "cmuxSurface": NSNull(),
                "cmuxSocketPath": NSNull(),
                "createdAt": 1000000,
                "updatedAt": 1000000,
            ]
            let r = try h.runHook("hook-user-prompt.sh", input: [:], existingStatus: existing)
            #expect(r.status?["status"] as? String == "working")
            #expect(r.status?["lastMessage"] is NSNull)
            #expect(r.status?["waitReason"] is NSNull)
            #expect(r.status?["toolFailure"] is NSNull)
        }

        @Test("clears a stale monitorActive flag — a fresh prompt means the developer is back")
        func clearsMonitorActive() throws {
            let h = try HookTestHelper()
            var existing = makeStatus(status: "waiting")
            existing["monitorActive"] = true
            existing["monitorExpiresAt"] = 9999999999999
            let r = try h.runHook("hook-user-prompt.sh", input: [:], existingStatus: existing)
            #expect(r.status?["monitorActive"] as? Bool == false)
            #expect(r.status?["monitorExpiresAt"] == nil || r.status?["monitorExpiresAt"] is NSNull)
        }

        @Test("records the first prompt and keeps it on later prompts")
        func recordsFirstPrompt() throws {
            let h = try HookTestHelper()
            let existing: [String: Any] = [
                "sessionId": "test-session",
                "pid": 99999,
                "status": "waiting",
                "createdAt": 1000000,
                "updatedAt": 1000000,
            ]
            let first = try h.runHook(
                "hook-user-prompt.sh", input: ["prompt": "Review PR #42 for me"], existingStatus: existing
            )
            #expect(first.status?["firstPrompt"] as? String == "Review PR #42 for me")

            let second = try h.runHook(
                "hook-user-prompt.sh", input: ["prompt": "now fix the tests"], existingStatus: first.status
            )
            #expect(second.status?["firstPrompt"] as? String == "Review PR #42 for me")
        }

        @Test("caps firstPrompt at 4000 characters")
        func truncatesFirstPrompt() throws {
            let h = try HookTestHelper()
            let long = String(repeating: "a", count: 5000)
            let r = try h.runHook("hook-user-prompt.sh", input: ["prompt": long])
            #expect((r.status?["firstPrompt"] as? String)?.count == 4000)
        }

        @Test("leaves firstPrompt unset when the input has no prompt")
        func noPromptNoField() throws {
            let h = try HookTestHelper()
            let existing: [String: Any] = [
                "sessionId": "test-session", "pid": 99999, "status": "waiting",
                "createdAt": 1000000, "updatedAt": 1000000,
            ]
            let r = try h.runHook("hook-user-prompt.sh", input: [:], existingStatus: existing)
            #expect(r.status?["firstPrompt"] == nil)
        }
    }

    // MARK: - AskUserQuestion payload

    @Suite("pendingQuestions")
    struct PendingQuestions {
        static let questions: [[String: Any]] = [[
            "question": "Stop it now?",
            "header": "Stop leaked sandbox",
            "options": [["label": "Yes", "description": "tear down"], ["label": "No"]],
        ]]

        @Test("PermissionRequest stores the full AskUserQuestion payload")
        func permissionStoresQuestions() throws {
            let h = try HookTestHelper()
            let r = try h.runHook("hook-permission.sh", input: [
                "tool_name": "AskUserQuestion",
                "tool_input": ["questions": Self.questions],
            ])
            let stored = r.status?["pendingQuestions"] as? [[String: Any]]
            #expect(stored?.first?["question"] as? String == "Stop it now?")
            #expect((stored?.first?["options"] as? [[String: Any]])?.count == 2)
        }

        @Test("PreToolUse stores the payload for AskUserQuestion and nulls it for other tools")
        func preToolUseSetsAndClears() throws {
            let h = try HookTestHelper()
            let ask = try h.runHook("hook-pre-tool.sh", input: [
                "tool_name": "AskUserQuestion", "tool_input": ["questions": Self.questions],
            ])
            let stored = ask.status?["pendingQuestions"] as? [[String: Any]]
            #expect(stored?.first?["question"] as? String == "Stop it now?")

            let bash = try h.runHook("hook-pre-tool.sh", input: [
                "tool_name": "Bash", "tool_input": ["command": "ls"],
            ], existingStatus: ask.status)
            #expect(bash.status?["pendingQuestions"] is NSNull)
        }

        @Test("UserPromptSubmit clears it")
        func userPromptClears() throws {
            let h = try HookTestHelper()
            let withQuestions = try h.runHook("hook-permission.sh", input: [
                "tool_name": "AskUserQuestion", "tool_input": ["questions": Self.questions],
            ]).status
            let r = try h.runHook("hook-user-prompt.sh", input: ["prompt": "yes"], existingStatus: withQuestions)
            #expect(r.status?["pendingQuestions"] is NSNull)
            #expect(r.status?["status"] as? String == "working")
        }

        @Test("other permissions clear it; PostToolUse and Stop clear it")
        func clearsOnOtherActivity() throws {
            let h = try HookTestHelper()
            let withQuestions = try h.runHook("hook-permission.sh", input: [
                "tool_name": "AskUserQuestion", "tool_input": ["questions": Self.questions],
            ]).status
            let other = try h.runHook("hook-permission.sh", input: [
                "tool_name": "Bash", "tool_input": ["command": "ls"],
            ], existingStatus: withQuestions)
            #expect(other.status?["pendingQuestions"] is NSNull)

            let post = try h.runHook("hook-post-tool.sh", input: [
                "tool_name": "AskUserQuestion", "tool_input": ["questions": Self.questions, "answers": [:]],
            ], existingStatus: withQuestions)
            #expect(post.status?["pendingQuestions"] is NSNull)

            let stop = try h.runHook("hook-stop.sh", input: ["last_assistant_message": "Done."], existingStatus: withQuestions)
            #expect(stop.status?["pendingQuestions"] is NSNull)
        }
    }

    // MARK: - Simple transitions

    @Suite("hook-post-tool")
    struct PostTool {
        @Test("sets working and clears waitReason")
        func setsWorking() throws {
            let h = try HookTestHelper()
            let r = try h.runHook("hook-post-tool.sh", input: [
                "tool_name": "Read",
                "tool_input": ["file_path": "/tmp/foo.txt"],
            ], existingStatus: makeWorkingStatus())
            #expect(r.status?["status"] as? String == "working")
            #expect(r.status?["waitReason"] is NSNull)
        }

        @Test("preserves permission when key does not match (sibling tool)")
        func preservesPermissionSibling() throws {
            let h = try HookTestHelper()
            var existing = makeStatus(status: "permission")
            existing["permissionKey"] = "blocked-tool-key"
            let r = try h.runHook("hook-post-tool.sh", input: [
                "tool_name": "Read",
                "tool_input": ["file_path": "/tmp/foo.txt"],
            ], existingStatus: existing)
            #expect(r.status?["status"] as? String == "permission")
        }

        @Test("clears permission when key matches (user granted permission)")
        func clearsPermissionMatching() throws {
            let h = try HookTestHelper()
            // First run the permission hook to get the real key
            let permResult = try h.runHook("hook-permission.sh", input: [
                "tool_name": "Read",
                "tool_input": ["file_path": "/tmp/foo.txt"],
            ], existingStatus: makeWorkingStatus())
            let key = permResult.status?["permissionKey"] as? String
            #expect(key != nil)

            // PostToolUse with the same tool should clear permission
            var existing = makeStatus(status: "permission")
            existing["permissionKey"] = key!
            let r = try h.runHook("hook-post-tool.sh", input: [
                "tool_name": "Read",
                "tool_input": ["file_path": "/tmp/foo.txt"],
            ], existingStatus: existing)
            #expect(r.status?["status"] as? String == "working")
        }

        // Rows: a real user turn, then the assistant reasons, runs a tool, and
        // only then asks. The tool_result between them is a `user` row — the
        // recovery must step over it, not stop there.
        private func transcript(in helper: HookTestHelper, rows: [String]) throws -> String {
            let url = helper.tempHome.appendingPathComponent("transcript-\(UUID().uuidString).jsonl")
            try rows.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
            return url.path
        }

        private func userTurn(_ text: String) -> String {
            #"{"type":"user","message":{"content":"\#(text)"}}"#
        }
        private func assistantText(_ text: String) -> String {
            #"{"type":"assistant","message":{"content":[{"type":"text","text":"\#(text)"}]}}"#
        }
        private func assistantToolUse(_ name: String) -> String {
            #"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"\#(name)","input":{}}]}}"#
        }
        private func toolResult(_ text: String) -> String {
            #"{"type":"user","message":{"content":[{"type":"tool_result","content":"\#(text)"}]}}"#
        }

        @Test("AskUserQuestion recovers reasoning across intervening tool calls")
        func recoversContextAcrossToolCalls() throws {
            let h = try HookTestHelper()
            let path = try transcript(in: h, rows: [
                userTurn("Review PR 321."),
                assistantText("The polling cap is a correct fix, but the action it prescribes is ambiguous."),
                assistantToolUse("Bash"),
                toolResult("diff output"),
                assistantText("Confirmed - line 140 exists as quoted. One finding this round."),
                assistantToolUse("AskUserQuestion"),
            ])
            let r = try h.runHook("hook-pre-tool.sh", input: [
                "tool_name": "AskUserQuestion",
                "tool_input": ["questions": [["question": "Post this finding as a PR comment?", "header": "Inline comment", "options": [["label": "Post it"]]]]],
                "transcript_path": path,
            ], existingStatus: makeWorkingStatus())
            let raw = r.status?["rawLastMessage"] as? String ?? ""
            // Both paragraphs of the turn survive, in order.
            #expect(raw.contains("The polling cap is a correct fix"))
            #expect(raw.contains("Confirmed - line 140 exists"))
            // The summary comes from the paragraph closest to the question.
            #expect((r.status?["lastMessage"] as? String ?? "").contains("Confirmed - line 140 exists"))
        }

        @Test("recovery stops at the previous user turn")
        func recoveryStopsAtUserTurn() throws {
            let h = try HookTestHelper()
            let path = try transcript(in: h, rows: [
                userTurn("First task."),
                assistantText("Text from an earlier turn that must not leak."),
                userTurn("Second task."),
                assistantText("Reasoning for the question."),
                assistantToolUse("AskUserQuestion"),
            ])
            let r = try h.runHook("hook-pre-tool.sh", input: [
                "tool_name": "AskUserQuestion",
                "tool_input": ["questions": [["question": "Which one?", "options": [["label": "A"]]]]],
                "transcript_path": path,
            ], existingStatus: makeWorkingStatus())
            let raw = r.status?["rawLastMessage"] as? String ?? ""
            #expect(raw.contains("Reasoning for the question."))
            #expect(!raw.contains("must not leak"))
        }

        @Test("no recoverable text leaves lastMessage null")
        func noRecoverableTextLeavesNull() throws {
            let h = try HookTestHelper()
            let path = try transcript(in: h, rows: [
                userTurn("Go."),
                assistantToolUse("AskUserQuestion"),
            ])
            let r = try h.runHook("hook-pre-tool.sh", input: [
                "tool_name": "AskUserQuestion",
                "tool_input": ["questions": [["question": "Which one?", "options": [["label": "A"]]]]],
                "transcript_path": path,
            ], existingStatus: makeWorkingStatus())
            #expect(r.status?["lastMessage"] is NSNull)
            #expect(r.status?["rawLastMessage"] is NSNull)
        }

        @Test("transitions waiting to working (plan execution resumes)")
        func transitionsWaitingToWorking() throws {
            let h = try HookTestHelper()
            var existing = makeStatus(status: "waiting")
            let r = try h.runHook("hook-post-tool.sh", input: [
                "tool_name": "Read",
                "tool_input": ["file_path": "/tmp/foo.txt"],
            ], existingStatus: existing)
            #expect(r.status?["status"] as? String == "working")
        }

        @Test("clears AskUserQuestion permission despite key mismatch (answers injected)")
        func clearsAskUserQuestionPermission() throws {
            // PermissionRequest stores a key for {questions}; PostToolUse for the
            // same AskUserQuestion carries {questions, answers}, so its key never
            // matches. The tool must still clear permission — otherwise the blob
            // stays stuck orange while the agent keeps working.
            let h = try HookTestHelper()
            var existing = makeStatus(status: "permission")
            existing["permissionTool"] = "AskUserQuestion"
            existing["permissionKey"] = "questions-only-key"
            let r = try h.runHook("hook-post-tool.sh", input: [
                "tool_name": "AskUserQuestion",
                "tool_input": ["questions": [], "answers": ["q": "a"]],
            ], existingStatus: existing)
            #expect(r.status?["status"] as? String == "working")
        }

        @Test("clears AskUserQuestion permission when a later tool runs")
        func clearsAskUserQuestionOnLaterTool() throws {
            // After answering, the agent resumes in the same turn; the next tool's
            // PostToolUse must clear the stale AskUserQuestion permission.
            let h = try HookTestHelper()
            var existing = makeStatus(status: "permission")
            existing["permissionTool"] = "AskUserQuestion"
            existing["permissionKey"] = "questions-only-key"
            let r = try h.runHook("hook-post-tool.sh", input: [
                "tool_name": "Edit",
                "tool_input": ["file_path": "/tmp/foo.swift", "old_string": "a", "new_string": "b"],
            ], existingStatus: existing)
            #expect(r.status?["status"] as? String == "working")
        }
    }

    @Suite("hook-pre-compact")
    struct PreCompact {
        @Test("sets status to compacting")
        func setsCompacting() throws {
            let h = try HookTestHelper()
            let r = try h.runHook("hook-pre-compact.sh", input: [:], existingStatus: makeWorkingStatus())
            #expect(r.status?["status"] as? String == "compacting")
        }

        @Test("saves the pre-compaction status, waitReason, and statusChangedAt")
        func savesPreCompactState() throws {
            let h = try HookTestHelper()
            var existing = makeStatus(status: "waiting")
            existing["waitReason"] = "question"
            existing["statusChangedAt"] = 1000
            let r = try h.runHook("hook-pre-compact.sh", input: [:], existingStatus: existing)
            let saved = r.status?["preCompact"] as? [String: Any]
            #expect(saved?["status"] as? String == "waiting")
            #expect(saved?["waitReason"] as? String == "question")
            #expect(saved?["statusChangedAt"] as? Int == 1000)
        }

        @Test("a second PreCompact keeps the first saved state")
        func keepsFirstSavedState() throws {
            let h = try HookTestHelper()
            var existing = makeStatus(status: "compacting")
            existing["preCompact"] = ["status": "waiting", "waitReason": "done", "statusChangedAt": 1000]
            let r = try h.runHook("hook-pre-compact.sh", input: [:], existingStatus: existing)
            let saved = r.status?["preCompact"] as? [String: Any]
            #expect(saved?["status"] as? String == "waiting")
        }
    }

    @Suite("hook-post-compact")
    struct PostCompact {
        @Test("sets working and clears waitReason")
        func setsWorking() throws {
            let h = try HookTestHelper()
            let existing = makeStatus(status: "compacting")
            let r = try h.runHook("hook-post-compact.sh", input: [:], existingStatus: existing)
            #expect(r.status?["status"] as? String == "working")
            #expect(r.status?["waitReason"] is NSNull)
        }

        @Test("background compaction restores the idle state and its timestamp")
        func restoresIdleState() throws {
            let h = try HookTestHelper()
            var existing = makeStatus(status: "compacting")
            existing["lastMessage"] = "Done with the refactor"
            existing["preCompact"] = ["status": "waiting", "waitReason": "done", "statusChangedAt": 1000]
            let r = try h.runHook("hook-post-compact.sh", input: [:], existingStatus: existing)
            #expect(r.status?["status"] as? String == "waiting")
            #expect(r.status?["waitReason"] as? String == "done")
            #expect(r.status?["statusChangedAt"] as? Int == 1000)
            #expect(r.status?["lastMessage"] as? String == "Done with the refactor")
            #expect(r.status?["preCompact"] == nil)
        }

        @Test("mid-turn compaction restores working")
        func restoresWorking() throws {
            let h = try HookTestHelper()
            var existing = makeStatus(status: "compacting")
            existing["preCompact"] = ["status": "working", "waitReason": NSNull(), "statusChangedAt": 1000]
            let r = try h.runHook("hook-post-compact.sh", input: [:], existingStatus: existing)
            #expect(r.status?["status"] as? String == "working")
            #expect(r.status?["preCompact"] == nil)
        }

        @Test("keeps a status that a later hook already set")
        func keepsNewerStatus() throws {
            let h = try HookTestHelper()
            var existing = makeStatus(status: "working")
            existing["preCompact"] = ["status": "waiting", "waitReason": "done", "statusChangedAt": 1000]
            let r = try h.runHook("hook-post-compact.sh", input: [:], existingStatus: existing)
            #expect(r.status?["status"] as? String == "working")
            #expect(r.status?["preCompact"] == nil)
        }

        @Test("full background compaction sequence returns to the idle state")
        func fullSequence() throws {
            let h = try HookTestHelper()
            var existing = makeStatus(status: "waiting")
            existing["waitReason"] = "question"
            existing["lastMessage"] = "Which option do you want?"
            existing["firstPrompt"] = "Plan the migration"
            existing["statusChangedAt"] = 1000
            try h.runHook("hook-pre-compact.sh", input: ["trigger": "auto"], existingStatus: existing)
            let mid = try h.runHook("hook-session-start.sh", input: ["source": "compact"])
            #expect(mid.status?["status"] as? String == "compacting")
            let r = try h.runHook("hook-post-compact.sh", input: ["trigger": "auto"])
            #expect(r.status?["status"] as? String == "waiting")
            #expect(r.status?["waitReason"] as? String == "question")
            #expect(r.status?["lastMessage"] as? String == "Which option do you want?")
            #expect(r.status?["firstPrompt"] as? String == "Plan the migration")
            #expect(r.status?["statusChangedAt"] as? Int == 1000)
        }
    }

    @Suite("hook-task-completed")
    struct TaskCompleted {
        @Test("sets taskCompletedAt timestamp")
        func setsTimestamp() throws {
            let h = try HookTestHelper()
            let before = Date().timeIntervalSince1970 * 1000
            let r = try h.runHook("hook-task-completed.sh", input: [:], existingStatus: makeWorkingStatus())
            let ts = r.status?["taskCompletedAt"] as? Double ?? 0
            #expect(ts >= before - 2000)
        }
    }
}

// MARK: - Helpers

private func makeWorkingStatus(sessionId: String = "test-session") -> [String: Any] {
    [
        "sessionId": sessionId,
        "pid": 99999,
        "status": "working",
        "lastMessage": NSNull(),
        "lastToolUse": NSNull(),
        "waitReason": NSNull(),
        "cwd": NSNull(),
        "agentType": NSNull(),
        "tty": NSNull(),
        "cmuxWorkspace": NSNull(),
        "cmuxSurface": NSNull(),
        "cmuxSocketPath": NSNull(),
        "createdAt": 1000000,
        "updatedAt": 1000000,
    ]
}

private func makeStatus(status: String, sessionId: String = "test-session") -> [String: Any] {
    var s = makeWorkingStatus(sessionId: sessionId)
    s["status"] = status
    return s
}
