import { createContext, useContext, useSyncExternalStore } from "react";
import type { AppSnapshot } from "../core/app/types";
import { workerClient, type WorkerClient } from "../worker/client";

export const ClientContext = createContext<WorkerClient>(workerClient);

export function useClient(): WorkerClient {
  return useContext(ClientContext);
}

export function useAppSnapshot(): AppSnapshot {
  const client = useClient();
  return useSyncExternalStore(client.subscribe, client.getSnapshot, client.getSnapshot);
}
