#if os(macOS)
import Foundation
import CoreFoundation
import MarkdownCityCore

/// Swift Writer protocol handler for one `--cli agent-write` request (§10).
/// Reads exactly one compact JSON request from stdin and prints one compact JSON response line.
enum AgentWriter {
    static let uuidRegex = "^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"
    static let commonActionKeys: Set<String> = [
        "v", "request_id", "action", "agent_device_id", "agent_name", "change_id",
        "note_id", "expected_op_id", "source_op_id", "content", "force",
    ]
    static let mutationActions: Set<String> = ["create", "append", "update", "restore", "delete", "resurrect"]
    static let allActions: Set<String> = mutationActions.union(["ensure_agent_state", "probe"])

    struct ParseError: Error {
        let code: String
        let message: String
        let requestId: String
    }

    struct ParsedRequest {
        var requestId: String
        var action: String
        var agentDeviceId: String?
        var agentName: String?
        var changeId: String?
        var noteId: String?
        var expectedOpId: String?
        var sourceOpId: String?
        var content: AgentContent?
        var force: Bool
    }

    static func run(_ args: [String]) {
        let raw = FileHandle.standardInput.readDataToEndOfFile()
        let requestId = extractRequestId(raw) ?? ""
        do {
            let parsed = try parseRequest(raw)
            let result = try execute(parsed, args: args)
            print("{\"ok\":true,\"request_id\":\(JsonUtil.escape(parsed.requestId)),\"result\":\(result)}")
        } catch let e as AgentWriteError {
            emitError(requestId, code: e.code, message: e.message, detailsJSON: e.detailsJSON)
        } catch let e as ParseError {
            emitError(e.requestId, code: e.code, message: e.message)
        } catch {
            emitError(requestId, code: "internal_error", message: error.localizedDescription)
        }
    }

    static func emitError(_ requestId: String, code: String, message: String, detailsJSON: String? = nil) {
        var s = "{\"ok\":false,\"request_id\":\(JsonUtil.escape(requestId)),\"error\":{\"code\":\(JsonUtil.escape(code)),\"message\":\(JsonUtil.escape(message))"
        if let d = detailsJSON, !d.isEmpty { s += ",\"details\":" + d }
        s += "}}"
        print(s)
    }

    static func extractRequestId(_ raw: Data) -> String? {
        guard !raw.isEmpty, let obj = try? JSONSerialization.jsonObject(with: raw), let dict = obj as? [String: Any] else { return nil }
        return dict["request_id"] as? String
    }

    static func isJSONBool(_ value: Any) -> Bool {
        guard let n = value as? NSNumber else { return false }
        return CFGetTypeID(n) == CFBooleanGetTypeID()
    }

    static func jsonInt(_ value: Any?) -> Int64? {
        guard let value = value, !isJSONBool(value) else { return nil }
        if let n = value as? NSNumber {
            if let d = value as? Double, d != floor(d) { return nil }
            return n.int64Value
        }
        return nil
    }

    static func isJSONNull(_ value: Any?) -> Bool {
        guard let value = value else { return true }
        return value is NSNull
    }

    static func parseRequest(_ raw: Data) throws -> ParsedRequest {
        guard !raw.isEmpty, let obj = try? JSONSerialization.jsonObject(with: raw), let dict = obj as? [String: Any] else {
            throw ParseError(code: "invalid_arguments", message: "request must be a JSON object", requestId: "")
        }
        let rawRequestId = (dict["request_id"] as? String) ?? ""
        func invalid(_ message: String) -> ParseError {
            ParseError(code: "invalid_arguments", message: message, requestId: rawRequestId)
        }
        for key in dict.keys where !commonActionKeys.contains(key) {
            throw invalid("unknown field: \(key)")
        }
        guard let v = jsonInt(dict["v"]), v == 1 else { throw invalid("unsupported or missing v") }
        guard let requestId = dict["request_id"] as? String, AgentWriteValidation.matches(requestId, uuidRegex) else {
            throw invalid("invalid request_id")
        }
        guard let action = dict["action"] as? String, allActions.contains(action) else {
            throw invalid("invalid action")
        }
        if action == "probe" {
            for key in dict.keys where !["v", "request_id", "action", "agent_device_id"].contains(key) {
                throw invalid("unexpected field for probe: \(key)")
            }
            if let rawAgent = dict["agent_device_id"], !isJSONNull(rawAgent) {
                guard let s = rawAgent as? String, AgentWriteValidation.isValidAgentDeviceId(s) else {
                    throw invalid("invalid agent_device_id")
                }
            }
            return ParsedRequest(requestId: requestId, action: action, agentDeviceId: nil, agentName: nil, changeId: nil, noteId: nil, expectedOpId: nil, sourceOpId: nil, content: nil, force: false)
        }
        guard let agentDeviceId = dict["agent_device_id"] as? String, !agentDeviceId.isEmpty else {
            throw invalid("missing agent_device_id")
        }
        guard let agentName = dict["agent_name"] as? String, !agentName.isEmpty else {
            throw invalid("missing agent_name")
        }
        guard let changeId = dict["change_id"] as? String, AgentWriteValidation.matches(changeId, uuidRegex) else {
            throw invalid("invalid change_id")
        }
        let noteId = try parseOptionalId(dict, "note_id", validator: AgentWriteValidation.isValidNoteId, error: invalid)
        let expectedOpId = try parseOptionalId(dict, "expected_op_id", validator: AgentWriteValidation.isValidOpId, error: invalid)
        let sourceOpId = try parseOptionalId(dict, "source_op_id", validator: AgentWriteValidation.isValidOpId, error: invalid)
        let content = try parseContent(dict["content"], error: invalid)
        var force = false
        if let rawForce = dict["force"], !isJSONNull(rawForce) {
            guard let n = rawForce as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else {
                throw invalid("force must be a boolean")
            }
            force = n.boolValue
            if action != "ensure_agent_state" { throw invalid("force is only valid for ensure_agent_state") }
        }
        return ParsedRequest(
            requestId: requestId, action: action, agentDeviceId: agentDeviceId, agentName: agentName,
            changeId: changeId, noteId: noteId, expectedOpId: expectedOpId, sourceOpId: sourceOpId,
            content: content, force: force
        )
    }

    static func parseOptionalId(
        _ dict: [String: Any], _ key: String,
        validator: (String) -> Bool,
        error: (String) -> ParseError
    ) throws -> String? {
        guard let raw = dict[key] else { return nil }
        if raw is NSNull { return nil }
        guard let s = raw as? String else { throw error("\(key) must be a string or null") }
        guard validator(s) else { throw error("invalid \(key)") }
        return s
    }

    static func parseContent(_ raw: Any?, error: (String) -> ParseError) throws -> AgentContent? {
        guard let raw = raw else { return nil }
        if raw is NSNull { return nil }
        guard let dict = raw as? [String: Any] else { throw error("content must be an object or null") }
        let allowed: Set<String> = ["title", "body", "tags"]
        for key in dict.keys where !allowed.contains(key) {
            throw error("unknown content field: \(key)")
        }
        guard let title = dict["title"] as? String else { throw error("content.title must be a string") }
        guard let body = dict["body"] as? String else { throw error("content.body must be a string") }
        guard let rawTags = dict["tags"], !(rawTags is NSNull), let arr = rawTags as? [Any] else {
            throw error("content.tags must be an array of strings")
        }
        var tags: [String] = []
        for item in arr {
            guard let t = item as? String else { throw error("content.tags must be an array of strings") }
            tags.append(t)
        }
        return AgentContent(title: title, body: body, tags: tags)
    }

    static func execute(_ req: ParsedRequest, args: [String]) throws -> String {
        if req.action == "probe" {
            let b = BuildInfo.current
            return "{\"protocol\":1,\"build\":{\"version_name\":\(JsonUtil.escape(b.versionName)),\"version_code\":\(b.versionCode),\"git_commit\":\(JsonUtil.escape(b.gitCommit)),\"build_type\":\(JsonUtil.escape(b.buildType))}}"
        }
        let (engine, _) = try CLI.makeEngine(args)
        if req.action == "ensure_agent_state" {
            if req.noteId != nil || req.expectedOpId != nil || req.sourceOpId != nil || req.content != nil {
                throw AgentWriteError.invalid("ensure_agent_state must not include note fields")
            }
            let res = try engine.ensureAgentState(
                agentDeviceId: req.agentDeviceId!, agentName: req.agentName!, force: req.force
            )
            return "{\"agent_device_id\":\(JsonUtil.escape(req.agentDeviceId!)),\"seq\":\(res.seq),\"queued\":\(res.queued ? "true" : "false")}"
        }
        guard let action = AgentWriteAction(rawValue: req.action) else {
            throw AgentWriteError.invalid("invalid action")
        }
        let res = try engine.agentWrite(
            action: action, agentDeviceId: req.agentDeviceId!, agentName: req.agentName!,
            noteId: req.noteId, expectedOpId: req.expectedOpId, sourceOpId: req.sourceOpId,
            content: req.content
        )
        return mutationResultJSON(res)
    }

    static func mutationResultJSON(_ res: AgentWriteResult) -> String {
        let previous = res.previousRevision.map { JsonUtil.escape($0) } ?? "null"
        let noteJson: String
        if let n = res.note, !res.deleted {
            noteJson = noteJSON(n, revision: res.opId)
        } else {
            noteJson = "null"
        }
        return "{\"note_id\":\(JsonUtil.escape(res.noteId)),\"op_id\":\(JsonUtil.escape(res.opId)),\"op_kind\":\(JsonUtil.escape(res.opKind)),\"previous_revision\":\(previous),\"created_at\":\(res.createdAt),\"updated_at\":\(res.updatedAt),\"deleted\":\(res.deleted ? "true" : "false"),\"note\":\(noteJson),\"agent_record_queued\":\(res.agentRecordQueued ? "true" : "false")}"
    }

    static func noteJSON(_ n: Note, revision: String) -> String {
        let cap = maxBodyChars()
        let scalars = n.body.unicodeScalars
        let total = scalars.count
        let truncated = total > cap
        let bodyStr: String
        if truncated {
            var view = String.UnicodeScalarView()
            view.append(contentsOf: scalars.prefix(cap))
            bodyStr = String(view)
        } else {
            bodyStr = n.body
        }
        return "{\"id\":\(JsonUtil.escape(n.id)),\"revision\":\(JsonUtil.escape(revision)),\"title\":\(JsonUtil.escape(n.title)),\"body\":\(JsonUtil.escape(bodyStr)),\"tags\":\(JsonUtil.stringArray(n.tags)),\"created_at\":\(n.createdAt),\"created_at_iso\":\(JsonUtil.escape(isoUTC(n.createdAt))),\"updated_at\":\(n.updatedAt),\"updated_at_iso\":\(JsonUtil.escape(isoUTC(n.updatedAt))),\"body_chars\":\(total),\"body_truncated\":\(truncated ? "true" : "false")}"
    }

    static func maxBodyChars() -> Int {
        if let raw = ProcessInfo.processInfo.environment["MDC_MAX_BODY_CHARS"] {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if let v = Int(trimmed), v >= 1000, v <= 5_000_000 { return v }
        }
        return 200_000
    }

    static func isoUTC(_ ms: Int64) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSS'Z'"
        return formatter.string(from: Date(timeIntervalSince1970: Double(ms) / 1000.0))
    }
}
#endif
