import { registerSW } from "virtual:pwa-register";

export interface PwaState {
  registered: boolean;
  needRefresh: boolean;
  offlineReady: boolean;
  registrationError: string;
}

let state: PwaState = {
  registered: false,
  needRefresh: false,
  offlineReady: false,
  registrationError: "",
};
let updateSw: ((reloadPage?: boolean) => Promise<void>) | null = null;
let started = false;
// Only prompt for an update when this page was already controlled by an older worker.
// Some engines can briefly report a waiting worker during the very first install.
let promptForRefresh = false;
const listeners = new Set<() => void>();

function emit(next: Partial<PwaState>): void {
  state = { ...state, ...next };
  for (const listener of listeners) listener();
}

export function initPwa(): void {
  if (started) return;
  started = true;
  try {
    promptForRefresh =
      typeof navigator !== "undefined" &&
      "serviceWorker" in navigator &&
      navigator.serviceWorker.controller !== null;
    updateSw = registerSW({
      immediate: true,
      onRegisteredSW() {
        emit({ registered: true });
      },
      onRegisterError(error: unknown) {
        emit({ registrationError: error instanceof Error ? error.message : "Service worker registration failed." });
      },
      onNeedRefresh() {
        if (!promptForRefresh) return;
        emit({ needRefresh: true });
      },
      onOfflineReady() {
        emit({ offlineReady: true });
      },
    });
  } catch {
    emit({ registrationError: "Service worker is not supported in this browser." });
  }
}

export function subscribePwa(listener: () => void): () => void {
  listeners.add(listener);
  return () => {
    listeners.delete(listener);
  };
}

export function getPwaState(): PwaState {
  return state;
}

export async function reloadForUpdate(): Promise<void> {
  if (updateSw) {
    await updateSw(true);
  } else {
    window.location.reload();
  }
}

export function dismissUpdate(): void {
  emit({ needRefresh: false });
}

export function dismissOfflineReady(): void {
  emit({ offlineReady: false });
}
