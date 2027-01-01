import type { AppSnapshot } from "../core/app/types";

export interface RpcRequest {
  id: number;
  method: string;
  params?: Record<string, unknown>;
}

export type RpcResponse =
  | { id: number; ok: true; result: unknown }
  | { id: number; ok: false; error: string };

export type WorkerMessage =
  | RpcResponse
  | { type: "snapshot"; snapshot: AppSnapshot }
  | { type: "progress"; id: number; progress: unknown }
  | { type: "reload" };
