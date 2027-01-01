#if os(macOS)
import Foundation
import MarkdownCityCore

/// Headless driver over the same core, store and sync engine as the GUI (used for E2E verification and scripting).
enum CLI {
    static func makeEngine(_ args: [String]) throws -> (SyncEngine, String) {
        var dbPath = defaultDBPath()
        if let db = value(args, "--db") { dbPath = db }
        let store = try SQLiteStore(path: dbPath)
        let priv = try SyncEngine.loadOrCreateIdentity(store: store)
        let engine = try SyncEngine(store: store, identityPriv: priv)
        return (engine, dbPath)
    }

    static func value(_ args: [String], _ flag: String) -> String? {
        guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    static func noteJSON(_ n: Note) -> String {
        let tags = JsonUtil.stringArray(n.tags)
        let body = JsonUtil.escape(n.body)
        return "{\"id\":\(JsonUtil.escape(n.id)),\"title\":\(JsonUtil.escape(n.title)),\"body\":\(body),\"tags\":\(tags),\"created_at\":\(n.createdAt),\"updated_at\":\(n.updatedAt),\"deleted\":\(n.deleted ? "true" : "false"),\"win_ts\":\(n.winTs),\"win_device\":\(JsonUtil.escape(n.winDevice)),\"win_op_id\":\(JsonUtil.escape(n.winOpId))}"
    }

    static func printJSON(_ s: String) {
        print(s)
    }

    static func entriesJSON(_ entries: [RelayEntry]) -> String {
        "[" + entries.map { "{\"url\":\(JsonUtil.escape($0.url)),\"read\":\($0.read),\"write\":\($0.write)}" }.joined(separator: ",") + "]"
    }

    static func run(_ args: [String]) {
        guard let cmd = args.first else {
            print("usage: --cli <create|update|delete|list|get|search|sync|identity|import-identity|pair-qr|import-qr|set-relays|relay-entries|relays|dump-outbox|ingest|stats|set-meta-sharing|meta-put|meta-get|rescan|agent-write> [--db path] ...")
            return
        }
        if cmd == "agent-write" {
            AgentWriter.run(args)
            return
        }
        do {
            switch cmd {
            case "create":
                let (engine, _) = try makeEngine(args)
                let title = value(args, "--title") ?? ""
                let body = value(args, "--body") ?? ""
                let tags = (value(args, "--tags") ?? "").split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                let n = try engine.createNote(title: title, body: body, tags: tags)
                printJSON(noteJSON(n))
            case "update":
                let (engine, _) = try makeEngine(args)
                guard let id = value(args, "--id") else { throw StoreError.invalid("missing --id") }
                let existing = try engine.store.getNote(id)
                let title = value(args, "--title") ?? existing?.title ?? ""
                let body = value(args, "--body") ?? existing?.body ?? ""
                let tags = value(args, "--tags").map { $0.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } } ?? existing?.tags ?? []
                let n = try engine.updateNote(id: id, title: title, body: body, tags: tags)
                printJSON(noteJSON(n))
            case "delete":
                let (engine, _) = try makeEngine(args)
                guard let id = value(args, "--id") else { throw StoreError.invalid("missing --id") }
                let ok = try engine.deleteNote(id: id)
                print("{\"deleted\":\(ok ? "true" : "false"),\"id\":\(JsonUtil.escape(id))}")
            case "list":
                let (engine, _) = try makeEngine(args)
                let notes = try engine.listNotes()
                print("[" + notes.map(noteJSON).joined(separator: ",") + "]")
            case "get":
                let (engine, _) = try makeEngine(args)
                guard let id = value(args, "--id") else { throw StoreError.invalid("missing --id") }
                if let n = try engine.store.getNote(id) { printJSON(noteJSON(n)) } else { print("null") }
            case "search":
                let (engine, _) = try makeEngine(args)
                let q = value(args, "--query") ?? ""
                let notes = try engine.searchNotes(q)
                print("[" + notes.map(noteJSON).joined(separator: ",") + "]")
            case "sync":
                let (engine, _) = try makeEngine(args)
                if let relays = value(args, "--relays") {
                    try engine.setRelays(relays.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) })
                }
                let summary = runAsyncAndWait { await engine.sync() }
                let relaysJson = summary.relays.map { r -> String in
                    let errs = "[\"" + r.publishErrors.map({ JsonUtil.escape($0) }).joined(separator: "\",\"") + "\"]"
                    let fetchErrJson: String
                    if let fe = r.fetchError { fetchErrJson = JsonUtil.escape(fe) } else { fetchErrJson = "null" }
                    let fetchOkJson = r.fetchOk ? "true" : "false"
                    return "{\"relay\":\(JsonUtil.escape(r.relay)),\"publish_attempts\":\(r.publishAttempts),\"publish_successes\":\(r.publishSuccesses),\"publish_errors\":\(errs),\"fetch_ok\":\(fetchOkJson),\"fetched_events\":\(r.fetchedEvents),\"fetch_error\":\(fetchErrJson)}"
                }
                let resurrectedJson = "[" + summary.resurrectedTitles.map { JsonUtil.escape($0) }.joined(separator: ",") + "]"
                let replacedJson = "[" + (summary.replacedRelays ?? []).map { "{\"old\":\(JsonUtil.escape($0.old)),\"new\":\(JsonUtil.escape($0.new))}" }.joined(separator: ",") + "]"
                let prefix = "{\"published\":\(summary.published),\"pending_remaining\":\(summary.pendingRemaining),\"fetched_events\":\(summary.fetchedEvents),\"applied_ops\":\(summary.appliedOps),\"applied_meta\":\(summary.appliedMeta),\"resurrected\":\(resurrectedJson),\"duplicates\":\(summary.duplicates),\"invalid\":\(summary.invalid),\"replaced_relays\":\(replacedJson),\"relays\":["
                print(prefix + relaysJson.joined(separator: ",") + "]}")
            case "identity":
                let (engine, _) = try makeEngine(args)
                print("{\"npub\":\(JsonUtil.escape(engine.npub)),\"pubkey\":\(JsonUtil.escape(engine.identityPubHex)),\"nsec\":\(JsonUtil.escape(engine.nsec)),\"device_id\":\(JsonUtil.escape(engine.deviceId))}")
            case "import-identity":
                let (engine, _) = try makeEngine(args)
                guard let key = value(args, "--key") else { throw StoreError.invalid("missing --key") }
                try engine.importIdentity(key)
                print("{\"npub\":\(JsonUtil.escape(engine.npub)),\"pubkey\":\(JsonUtil.escape(engine.identityPubHex)),\"nsec\":\(JsonUtil.escape(engine.nsec))}")
            case "pair-qr":
                let (engine, _) = try makeEngine(args)
                let payload = engine.identityQRPayload()
                print("{\"payload\":\(JsonUtil.escape(payload)),\"nsec\":\(JsonUtil.escape(engine.nsec)),\"npub\":\(JsonUtil.escape(engine.npub)),\"pubkey\":\(JsonUtil.escape(engine.identityPubHex)),\"relays\":\(JsonUtil.stringArray(engine.relayURLs)),\"relay_entries\":\(entriesJSON(engine.relayEntries))}")
            case "import-qr":
                let (engine, _) = try makeEngine(args)
                guard let payload = value(args, "--payload") else { throw StoreError.invalid("missing --payload") }
                _ = try engine.importIdentity(fromQR: payload)
                print("{\"npub\":\(JsonUtil.escape(engine.npub)),\"pubkey\":\(JsonUtil.escape(engine.identityPubHex)),\"nsec\":\(JsonUtil.escape(engine.nsec)),\"relays\":\(JsonUtil.stringArray(engine.relayURLs)),\"relay_entries\":\(entriesJSON(engine.relayEntries))}")
            case "set-relays":
                let (engine, _) = try makeEngine(args)
                if let spec = value(args, "--spec") {
                    try engine.setRelayText(spec)
                } else {
                    guard let relays = value(args, "--relays") else { throw StoreError.invalid("missing --relays") }
                    try engine.setRelays(relays.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) })
                }
                print("{\"relays\":\(JsonUtil.stringArray(engine.relayURLs)),\"relay_entries\":\(entriesJSON(engine.relayEntries))}")
            case "relay-entries":
                let (engine, _) = try makeEngine(args)
                print("{\"relays\":\(JsonUtil.stringArray(engine.relayURLs)),\"relay_entries\":\(entriesJSON(engine.relayEntries)),\"relay_list_dirty\":\(engine.relayListDirty ? "true" : "false")}")
            case "relays":
                let (engine, _) = try makeEngine(args)
                print("{\"relays\":\(JsonUtil.stringArray(engine.relayURLs))}")
            case "dump-outbox":
                let (engine, _) = try makeEngine(args)
                let pending = try engine.store.pendingOutbox()
                let arr = pending.map { "{\"note_id\":\(JsonUtil.escape($0.noteId)),\"op_id\":\(JsonUtil.escape($0.opId)),\"wrap_event_id\":\(JsonUtil.escape($0.wrapEventId)),\"wrap_json\":\(JsonUtil.escape($0.wrapJson)),\"published\":\($0.published ? "true" : "false")}" }
                print("[" + arr.joined(separator: ",") + "]")
            case "ingest":
                let (engine, _) = try makeEngine(args)
                guard let ev = value(args, "--event") else { throw StoreError.invalid("missing --event") }
                let outcome = engine.ingest(wrapJson: ev)
                switch outcome {
                case .applied(let noteId, let op, let resurrected): print("{\"outcome\":\"applied\",\"note_id\":\(JsonUtil.escape(noteId)),\"op\":\(JsonUtil.escape(op)),\"resurrected\":\(resurrected ? "true" : "false")}")
                case .appliedMeta(let noteId, let opId): print("{\"outcome\":\"applied_meta\",\"note_id\":\(JsonUtil.escape(noteId)),\"op_id\":\(JsonUtil.escape(opId))}")
                case .appliedClientState(let deviceId): print("{\"outcome\":\"applied_client_state\",\"device_id\":\(JsonUtil.escape(deviceId))}")
                case .duplicate: print("{\"outcome\":\"duplicate\"}")
                case .unsupported(let version):
                    let v = version.map { JsonUtil.escape($0) } ?? "null"
                    print("{\"outcome\":\"unsupported\",\"version\":\(v)}")
                case .invalid(let m): print("{\"outcome\":\"invalid\",\"error\":\(JsonUtil.escape(m))}")
                }
            case "set-meta-sharing":
                let (engine, _) = try makeEngine(args)
                guard let raw = value(args, "--enabled")?.lowercased() else { throw StoreError.invalid("missing --enabled") }
                let enabled: Bool
                switch raw {
                case "1", "true", "on", "yes": enabled = true
                case "0", "false", "off", "no": enabled = false
                default: throw StoreError.invalid("invalid --enabled value (use true/false)")
                }
                try engine.setMetaSharing(enabled)
                print("{\"share_meta\":\(enabled ? "true" : "false")}")
            case "meta-put":
                let (engine, _) = try makeEngine(args)
                guard let id = value(args, "--id") else { throw StoreError.invalid("missing --id") }
                guard let summary = value(args, "--summary") else { throw StoreError.invalid("missing --summary") }
                let keywords = (value(args, "--keywords") ?? "").split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                let model = value(args, "--model") ?? "cli#1"
                let sidecar = try engine.publishSidecar(noteId: id, summary: summary, keywords: keywords, model: model)
                printJSON(sidecar.toJSONString())
            case "meta-get":
                let (engine, _) = try makeEngine(args)
                guard let id = value(args, "--id") else { throw StoreError.invalid("missing --id") }
                if let sidecar = try engine.store.displaySidecar(noteId: id) {
                    printJSON(sidecar.toJSONString())
                } else {
                    print("null")
                }
            case "rescan":
                let (engine, _) = try makeEngine(args)
                try engine.rescanHistory()
                print("{\"rescan\":true}")
            case "stats":
                let (engine, _) = try makeEngine(args)
                let notes = try engine.listNotes()
                let ops = try engine.store.opCount()
                let pending = try engine.store.outboxPendingCount()
                let sidecars = try engine.store.sidecarCount()
                print("{\"notes\":\(notes.count),\"ops\":\(ops),\"outbox_pending\":\(pending),\"sidecars\":\(sidecars),\"db\":\(JsonUtil.escape(engine.store.path))}")
            default:
                print("unknown command: \(cmd)")
            }
        } catch {
            FileHandle.standardError.write(Data(("error: \(error.localizedDescription)\n").utf8))
            exit(1)
        }
    }

    /// Runs an async operation synchronously (CLI only).
    static func runAsyncAndWait<T>(_ op: @escaping () async -> T) -> T {
        let semaphore = DispatchSemaphore(value: 0)
        var result: T!
        Task {
            result = await op()
            semaphore.signal()
        }
        semaphore.wait()
        return result
    }
}

#endif
