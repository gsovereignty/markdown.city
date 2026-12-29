import { AppService } from "../core/app/appService";
import type { AppSnapshot } from "../core/app/types";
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

const ready: Promise<AppService> = AppService.create().then(async (service) => {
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

async function dispatch(service: AppService, method: string, params: Record<string, unknown> | undefined): Promise<unknown> {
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
    const result = await dispatch(service, req.method, req.params);
    scope.postMessage({ id: req.id, ok: true, result });
  } catch (err) {
    scope.postMessage({ id: req.id, ok: false, error: errorMessage(err) });
  }
};

