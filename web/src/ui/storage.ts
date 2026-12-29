export interface StorageStatus {
  persistSupported: boolean;
  persisted: boolean | null;
  usage: number | null;
  quota: number | null;
}

export async function getStorageStatus(): Promise<StorageStatus> {
  let persistSupported = false;
  let persisted: boolean | null = null;
  let usage: number | null = null;
  let quota: number | null = null;
  try {
    const storage = navigator.storage as StorageManager | undefined;
    if (storage && typeof storage.persisted === "function") {
      persistSupported = true;
      persisted = await storage.persisted();
    }
    if (storage && typeof storage.estimate === "function") {
      const est = await storage.estimate();
      if (typeof est.usage === "number") usage = est.usage;
      if (typeof est.quota === "number") quota = est.quota;
    }
  } catch {
    /* storage manager unavailable */
  }
  return { persistSupported, persisted, usage, quota };
}

export async function requestPersist(): Promise<boolean | null> {
  try {
    const storage = navigator.storage as StorageManager | undefined;
    if (!storage || typeof storage.persist !== "function") return null;
    return await storage.persist();
  } catch {
    return false;
  }
}

export function formatBytes(bytes: number): string {
  if (!Number.isFinite(bytes) || bytes < 0) return "unknown";
  if (bytes < 1024) return bytes + " B";
  const kb = bytes / 1024;
  if (kb < 1024) return kb.toFixed(1) + " KB";
  const mb = kb / 1024;
  if (mb < 1024) return mb.toFixed(1) + " MB";
  return (mb / 1024).toFixed(2) + " GB";
}
