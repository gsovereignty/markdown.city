import { AppService } from "../core/app/appService";
import type { AppSnapshot } from "../core/app/types";
import type {
  PublicMediaOutcome,
  PublicPublishMetadataInput,
  PublicPublishProgress,
  PublicRelayOutcome,
} from "../core/public/publish";
import { errorMessage } from "../core/errors";
import type { RpcRequest, WorkerMessage } from "./protocol";

const scope = self as unknown as {
  postMessage: (message: WorkerMessage) => void;
  onmessage: ((ev: MessageEvent) => void) | null;
};

let bc: BroadcastChannel | null = null;
try {
  bc = new BroadcastChannel("markdown-city");
} catch {
  bc = null;
}

function allowsLoopbackBlossom(): boolean {
  try {
    return import.meta.env.DEV === true || import.meta.env.MODE === "e2e";
  } catch {
    return false;
  }
}

const ready: Promise<AppService> = AppService.create({ allowLoopbackBlossom: allowsLoopbackBlossom() }).then(async (service) => {
  await service.bootstrap();
  service.setNotifier(
    (snapshot) => scope.postMessage({ type: "snapshot", snapshot }),
    (message) => {
      try {
        bc?.postMessage(message);
      } catch {
        /* BroadcastChannel closed */
      }
    },
  );
  return service;
});

if (bc) {
  bc.onmessage = async (ev: MessageEvent) => {
    const msg = ev.data as { type?: string } | null;
    if (!msg || typeof msg !== "object") return;
    if (msg.type === "cleared") {
      scope.postMessage({ type: "reload" });
      return;
    }
    if (msg.type === "changed") {
      try {
        const service = await ready;
        await service.emitSnapshot();
      } catch {
        scope.postMessage({ type: "reload" });
      }
    }
  };
}

function str(params: Record<string, unknown> | undefined, key: string): string {
  const value = params?.[key];
  if (typeof value !== "string") throw new Error("Invalid parameter: " + key);
  return value;
}

function optStr(params: Record<string, unknown> | undefined, key: string): string | undefined {
  const value = params?.[key];
  if (value === undefined || value === null) return undefined;
  if (typeof value !== "string") throw new Error("Invalid parameter: " + key);
  return value;
}

function bool(params: Record<string, unknown> | undefined, key: string): boolean {
  const value = params?.[key];
  if (typeof value !== "boolean") throw new Error("Invalid parameter: " + key);
  return value;
}

function optBool(params: Record<string, unknown> | undefined, key: string): boolean {
  const value = params?.[key];
  if (value === undefined || value === null) return false;
  if (typeof value !== "boolean") throw new Error("Invalid parameter: " + key);
  return value;
}

function strArray(params: Record<string, unknown> | undefined, key: string): string[] {
  const value = params?.[key];
  if (!Array.isArray(value) || !value.every((v) => typeof v === "string")) throw new Error("Invalid parameter: " + key);
  return value as string[];
}

function relayOutcomes(params: Record<string, unknown> | undefined, key: string): PublicRelayOutcome[] {
  const value = params?.[key];
  if (!Array.isArray(value) || value.length > 100) throw new Error("Invalid parameter: " + key);
  return value.map((item) => {
    if (!item || typeof item !== "object") throw new Error("Invalid parameter: " + key);
    const record = item as Record<string, unknown>;
    if (typeof record.relay !== "string" || record.relay.length === 0 || record.relay.length > 2048) {
      throw new Error("Invalid parameter: " + key);
    }
    if (typeof record.ok !== "boolean") throw new Error("Invalid parameter: " + key);
    const error = record.error;
    if (error !== null && error !== undefined && typeof error !== "string") throw new Error("Invalid parameter: " + key);
    return { relay: record.relay, ok: record.ok, error: record.ok ? null : (error as string | null | undefined) ?? null };
  });
}

function optionalPublishMetadata(params: Record<string, unknown> | undefined): PublicPublishMetadataInput | undefined {
  const value = params?.metadata;
  if (value === undefined || value === null) return undefined;
  if (typeof value !== "object" || Array.isArray(value)) throw new Error("Invalid parameter: metadata");
  const record = value as Record<string, unknown>;
  const out: PublicPublishMetadataInput = {};
  if (record.summary !== undefined && record.summary !== null) {
    if (typeof record.summary !== "string" || record.summary.length > 4000) throw new Error("Invalid parameter: metadata.summary");
    out.summary = record.summary;
  }
  if (record.image !== undefined && record.image !== null) {
    if (typeof record.image !== "string" || record.image.length > 2048) throw new Error("Invalid parameter: metadata.image");
    out.image = record.image;
  }
  if (record.language !== undefined && record.language !== null) {
    if (typeof record.language !== "string" || record.language.length > 16) throw new Error("Invalid parameter: metadata.language");
    out.language = record.language;
  }
  return out;
}

function optionalMediaOutcomes(params: Record<string, unknown> | undefined, key: string): PublicMediaOutcome[] | undefined {
  const value = params?.[key];
  if (value === undefined || value === null) return undefined;
  if (!Array.isArray(value) || value.length > 100) throw new Error("Invalid parameter: " + key);
  return value.map((item) => {
    if (!item || typeof item !== "object") throw new Error("Invalid parameter: " + key);
    const record = item as Record<string, unknown>;
    if (typeof record.server !== "string" || record.server.length === 0 || record.server.length > 2048) {
      throw new Error("Invalid parameter: " + key);
    }
    if (typeof record.sha256 !== "string" || !/^[0-9a-f]{64}$/.test(record.sha256)) throw new Error("Invalid parameter: " + key);
    if (typeof record.ok !== "boolean") throw new Error("Invalid parameter: " + key);
    const error = record.error;
    if (error !== null && error !== undefined && typeof error !== "string") throw new Error("Invalid parameter: " + key);
    const url = record.url;
    if (url !== null && url !== undefined && typeof url !== "string") throw new Error("Invalid parameter: " + key);
    return {
      server: record.server,
      sha256: record.sha256,
      ok: record.ok,
      error: record.ok ? null : ((error as string | null | undefined) ?? null),
      url: (url as string | null | undefined) ?? null,
    };
  });
}

async function dispatch(
  service: AppService,
  method: string,
  params: Record<string, unknown> | undefined,
  onProgress?: (progress: PublicPublishProgress) => void,
): Promise<unknown> {
  switch (method) {
    case "getSnapshot":
      return service.buildSnapshot();
    case "ping":
      return true;
    case "createIdentity":
      return service.createIdentity(optStr(params, "passphrase"));
    case "importIdentity": {
      let keepLocalNotes: boolean | undefined;
      if (params && params.keepLocalNotes !== undefined && params.keepLocalNotes !== null) {
        keepLocalNotes = bool(params, "keepLocalNotes");
      }
      return service.importIdentity(str(params, "raw"), optStr(params, "passphrase"), keepLocalNotes);
    }
    case "unlock":
      return service.unlock(str(params, "passphrase"));
    case "lock":
      return service.lock();
    case "enableVault":
      return service.enableVault(str(params, "passphrase"));
    case "disableVault":
      return service.disableVault(str(params, "passphrase"));
    case "getSecretIdentity":
      return service.getSecretIdentity();
    case "getPairingPayload":
      return service.getPairingPayload();
    case "createNote":
      return service.createNote();
    case "saveNote":
      return service.saveNote(str(params, "id"), str(params, "body"), strArray(params, "tags"));
    case "saveDraftAsNew":
      return service.saveDraftAsNew(str(params, "body"), strArray(params, "tags"));
    case "deleteNote":
      return service.deleteNote(str(params, "id"));
    case "getHistory":
      return service.getHistory(str(params, "noteId"));
    case "restoreHistory":
      return service.restoreHistory(str(params, "noteId"), str(params, "title"), str(params, "body"), strArray(params, "tags"));
    case "publishSidecar":
      return service.publishSidecar(str(params, "noteId"), str(params, "summary"), strArray(params, "keywords"), str(params, "model"));
    case "publishPublicNote":
      return service.publishPublicNote(str(params, "noteId"), optionalPublishMetadata(params), onProgress);
    case "retryPublicNoteRelays":
      return service.retryPublicNoteRelays(
        str(params, "noteId"),
        str(params, "eventJson"),
        relayOutcomes(params, "previousRelays"),
        optionalMediaOutcomes(params, "previousMedia"),
        onProgress,
      );
    case "getPublishMetadata":
      return service.getPublishMetadata(str(params, "noteId"));
    case "getPublishState":
      return service.getPublishState(str(params, "noteId"));
    case "setMediaServers":
      return service.setMediaServers(strArray(params, "servers"));
    case "uploadPublicImage": {
      const bytes = params?.bytes;
      if (!(bytes instanceof Uint8Array) || bytes.length === 0 || bytes.length > 21 * 1024 * 1024) {
        throw new Error("Invalid parameter: bytes");
      }
      return service.uploadPublicImage(bytes, str(params, "mime"), optStr(params, "filename"));
    }
    case "setMetaSharing":
      return service.setMetaSharing(bool(params, "enabled"));
    case "setRelayText":
      return service.setRelayText(str(params, "text"), optBool(params, "secureOnly"));
    case "resetRelays":
      return service.resetRelays(optBool(params, "secureOnly"));
    case "syncNow":
      return service.syncNow();
    case "rescanRelayHistory":
      return service.rescanRelayHistory();
    case "exportBackup":
      return service.exportBackup(str(params, "passphrase"), bool(params, "includeIdentity"));
    case "importBackup":
      return service.importBackup(str(params, "content"), str(params, "passphrase"), bool(params, "restoreIdentity"));
    case "clearLocalData":
      return service.clearLocalData();
    default:
      throw new Error("Unknown method: " + method);
  }
}

scope.onmessage = async (ev: MessageEvent) => {
  const req = ev.data as RpcRequest | null;
  if (!req || typeof req !== "object" || typeof req.id !== "number" || typeof req.method !== "string") return;
  try {
    const service = await ready;
    const onProgress = (progress: PublicPublishProgress) => {
      scope.postMessage({ type: "progress", id: req.id, progress });
    };
    const result = await dispatch(service, req.method, req.params, onProgress);
    scope.postMessage({ id: req.id, ok: true, result });
  } catch (err) {
    scope.postMessage({ id: req.id, ok: false, error: errorMessage(err) });
  }
};

