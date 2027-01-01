import { emptySnapshot, type AppSnapshot } from "../core/app/types";
import type { RpcRequest, RpcResponse, WorkerMessage } from "./protocol";

interface Pending {
  resolve: (value: unknown) => void;
  reject: (err: Error) => void;
  onProgress?: (progress: unknown) => void;
}

export class WorkerClient {
  private worker: Worker;
  private snapshot: AppSnapshot = emptySnapshot();
  private listeners = new Set<() => void>();
  private pending = new Map<number, Pending>();
  private nextId = 1;
  public readonly ready: Promise<AppSnapshot>;

  constructor() {
    this.worker = new Worker(new URL("./worker.ts", import.meta.url), { type: "module" });
    this.worker.onmessage = (ev: MessageEvent) => {
      const msg = ev.data as WorkerMessage | null;
      if (!msg || typeof msg !== "object") return;
      if ("type" in msg && msg.type === "progress") {
        const p = this.pending.get(msg.id);
        if (p?.onProgress) {
          try {
            p.onProgress(msg.progress);
          } catch {
            /* progress listeners must never break the RPC */
          }
        }
        return;
      }
      if ("id" in msg && typeof msg.id === "number" && "ok" in msg) {
        const resp = msg as RpcResponse;
        const p = this.pending.get(resp.id);
        if (!p) return;
        this.pending.delete(resp.id);
        if (resp.ok) p.resolve(resp.result);
        else p.reject(new Error(resp.error));
        return;
      }
      if ("type" in msg && msg.type === "snapshot") {
        this.setSnapshot(msg.snapshot);
      } else if ("type" in msg && msg.type === "reload") {
        window.location.reload();
      }
    };
    this.worker.onerror = () => {
      for (const p of this.pending.values()) p.reject(new Error("Background worker error"));
      this.pending.clear();
    };
    this.ready = this.call<AppSnapshot>("getSnapshot").then((snapshot) => {
      this.setSnapshot(snapshot);
      return snapshot;
    });
  }

  call<T>(method: string, params?: Record<string, unknown>, onProgress?: (progress: unknown) => void): Promise<T> {
    const id = this.nextId++;
    const req: RpcRequest = { id, method, params };
    return new Promise<T>((resolve, reject) => {
      this.pending.set(id, { resolve: resolve as (value: unknown) => void, reject, onProgress });
      try {
        this.worker.postMessage(req);
      } catch (err) {
        this.pending.delete(id);
        reject(err instanceof Error ? err : new Error(String(err)));
      }
    });
  }

  private setSnapshot(snapshot: AppSnapshot): void {
    this.snapshot = snapshot;
    for (const listener of this.listeners) listener();
  }

  subscribe = (listener: () => void): (() => void) => {
    this.listeners.add(listener);
    return () => {
      this.listeners.delete(listener);
    };
  };

  getSnapshot = (): AppSnapshot => this.snapshot;
}

export const workerClient = new WorkerClient();
