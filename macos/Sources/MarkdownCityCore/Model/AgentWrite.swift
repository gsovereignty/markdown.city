import Foundation

/// Structured error surfaced by the Swift Writer to the notes bridge (§10.2).
/// `detailsJSON` is an already-serialized JSON object (e.g. conflict details).
public struct AgentWriteError: Error, LocalizedError {
    public let code: String
    public let message: String
    public let detailsJSON: String?

    public init(_ code: String, _ message: String, detailsJSON: String? = nil) {
        self.code = code
        self.message = message
        self.detailsJSON = detailsJSON
    }

    public var errorDescription: String? { message }

    public static func invalid(_ message: String) -> AgentWriteError {
        AgentWriteError("invalid_arguments", message)
    }

    public static func conflict(currentRevision: String?, deleted: Bool, updatedAt: Int64) -> AgentWriteError {
        let rev = currentRevision.map { JsonUtil.escape($0) } ?? "null"
        let details = "{\"current_revision\":\(rev),\"deleted\":\(deleted ? "true" : "false"),\"updated_at\":\(updatedAt)}"
        return AgentWriteError("conflict", "note revision changed", detailsJSON: details)
    }
}

public struct AgentContent: Equatable {
    public var title: String
    public var body: String
    public var tags: [String]

    public init(title: String, body: String, tags: [String]) {
        self.title = title
        self.body = body
        self.tags = tags
    }
}

public enum AgentWriteAction: String {
    case create, append, update, restore, delete, resurrect
}

public struct AgentWriteResult {
    public var noteId: String
    public var opId: String
    public var opKind: String
    public var previousRevision: String?
    public var createdAt: Int64
    public var updatedAt: Int64
    public var deleted: Bool
    public var note: Note?
    public var agentRecordQueued: Bool

    public init(
        noteId: String, opId: String, opKind: String, previousRevision: String?,
        createdAt: Int64, updatedAt: Int64, deleted: Bool, note: Note?, agentRecordQueued: Bool
    ) {
        self.noteId = noteId
        self.opId = opId
        self.opKind = opKind
        self.previousRevision = previousRevision
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deleted = deleted
        self.note = note
        self.agentRecordQueued = agentRecordQueued
    }
}

public enum AgentWriteValidation {
    public static let agentDeviceIdRegex = "^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$"
    public static let slugRegex = "^[a-z0-9][a-z0-9._-]{0,31}$"
    public static let opIdRegex = "^[0-9a-f]{16,64}$"
    public static let maxTitleCodePoints = 4096
    public static let maxBodyBytes = 4 * 1024 * 1024
    public static let maxTags = 64
    public static let maxTagCodePoints = 128

    public static func matches(_ s: String, _ pattern: String) -> Bool {
        s.range(of: pattern, options: .regularExpression) != nil
    }

    public static func isValidAgentDeviceId(_ s: String) -> Bool { matches(s, agentDeviceIdRegex) }
    public static func isValidSlug(_ s: String) -> Bool { matches(s, slugRegex) }
    public static func isValidNoteId(_ s: String) -> Bool { Operation.isValidNoteId(s) }
    public static func isValidOpId(_ s: String) -> Bool { matches(s, opIdRegex) }

    public static func validateContent(_ content: AgentContent) throws {
        if content.title.unicodeScalars.count > maxTitleCodePoints {
            throw AgentWriteError.invalid("title exceeds 4096 code points")
        }
        if content.body.utf8.count > maxBodyBytes {
            throw AgentWriteError.invalid("body exceeds write size limit")
        }
        if content.tags.count > maxTags {
            throw AgentWriteError.invalid("too many tags")
        }
        var seen = Set<String>()
        for tag in content.tags {
            if tag.isEmpty || tag.unicodeScalars.count > maxTagCodePoints {
                throw AgentWriteError.invalid("invalid tag")
            }
            if !seen.insert(tag).inserted {
                throw AgentWriteError.invalid("duplicate tag")
            }
        }
    }
}

/// Attribution resolution for a Note Operation device id (§4.3).
public struct DeviceActor: Equatable {
    public var deviceId: String
    public var deviceType: String
    public var deviceLabel: String
    public var agentName: String?
    public var agentDeviceId: String
    public var build: ClientBuildInfo?

    public init(deviceId: String, deviceType: String, deviceLabel: String, agentName: String?, agentDeviceId: String, build: ClientBuildInfo? = nil) {
        self.deviceId = deviceId
        self.deviceType = deviceType
        self.deviceLabel = deviceLabel
        self.agentName = agentName
        self.agentDeviceId = agentDeviceId
        self.build = build
    }
}
