export interface RelayTransport {
  publish(eventJson: string, relayUrl: string): Promise<string>;
  fetch(filterJson: string, relayUrl: string): Promise<string[]>;
}

export interface RelayTimeouts {
  connectMs: number;
  ackMs: number;
  fetchMs: number;
}

export const DEFAULT_RELAY_TIMEOUTS: RelayTimeouts = { connectMs: 10000, ackMs: 10000, fetchMs: 20000 };

function validateRelayURL(url: string): void {
  let parsed: URL;
  try {
    parsed = new URL(url);
  } catch {
    throw new Error("invalid relay url: " + url);
  }
  const scheme = parsed.protocol.toLowerCase();
  if (scheme !== "ws:" && scheme !== "wss:") throw new Error("invalid relay url: " + url);
}

function connect(url: string, timeoutMs: number): Promise<WebSocket> {
  return new Promise((resolve, reject) => {
    validateRelayURL(url);
    let settled = false;
    let ws: WebSocket;
    try {
      ws = new WebSocket(url);
    } catch (err) {
      reject(new Error("connect failed: " + (err instanceof Error ? err.message : String(err))));
      return;
    }
    const timer = setTimeout(() => {
      if (settled) return;
      settled = true;
      try {
        ws.close();
      } catch {
        /* ignore */
      }
      reject(new Error("timeout after " + Math.round(timeoutMs / 1000) + "s"));
    }, timeoutMs);
    ws.addEventListener("open", () => {
      if (settled) {
        try {
          ws.close();
        } catch {
          /* ignore */
        }
        return;
      }
      settled = true;
      clearTimeout(timer);
      resolve(ws);
    });
    ws.addEventListener("error", () => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      try {
        ws.close();
      } catch {
        /* ignore */
      }
      reject(new Error("connection error"));
    });
    ws.addEventListener("close", () => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      reject(new Error("connection closed"));
    });
  });
}

interface MessageSession<T> {
  ws: WebSocket;
  promise: Promise<T>;
}

function runSession<T>(
  ws: WebSocket,
  timeoutMs: number,
  timeoutMessage: string,
  firstFrame: string,
  onMessage: (parsed: unknown[], resolve: (value: T) => void, reject: (err: Error) => void) => void,
  onClose?: () => void,
): Promise<T> {
  return new Promise<T>((resolvePromise, rejectPromise) => {
    let settled = false;
    const cleanup = () => {
      ws.removeEventListener("message", messageHandler);
      ws.removeEventListener("error", errorHandler);
      ws.removeEventListener("close", closeHandler);
    };
    const finish = (fn: (v: any) => void, value: any) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      cleanup();
      try {
        ws.close();
      } catch {
        /* ignore */
      }
      fn(value);
    };
    const resolve = (value: T) => finish(resolvePromise, value);
    const reject = (err: Error) => finish(rejectPromise, err);
    const timer = setTimeout(() => reject(new Error(timeoutMessage)), timeoutMs);
    const messageHandler = (ev: MessageEvent) => {
      let parsed: unknown;
      try {
        parsed = JSON.parse(typeof ev.data === "string" ? ev.data : String(ev.data));
      } catch {
        return;
      }
      if (!Array.isArray(parsed)) return;
      onMessage(parsed, resolve, reject);
    };
    const errorHandler = () => reject(new Error("connection error"));
    const closeHandler = () => {
      if (onClose) onClose();
      reject(new Error("connection closed"));
    };
    ws.addEventListener("message", messageHandler);
    ws.addEventListener("error", errorHandler);
    ws.addEventListener("close", closeHandler);
    try {
      ws.send(firstFrame);
    } catch (err) {
      reject(new Error("send failed: " + (err instanceof Error ? err.message : String(err))));
    }
  });
}

/** Minimal NIP-01 WebSocket client: EVENT/OK and REQ/EVENT/EOSE/CLOSE. */
export class RelayClient implements RelayTransport {
  private timeouts: RelayTimeouts;

  constructor(timeouts: Partial<RelayTimeouts> = {}) {
    this.timeouts = { ...DEFAULT_RELAY_TIMEOUTS, ...timeouts };
  }

  async publish(eventJson: string, relayUrl: string): Promise<string> {
    const ws = await connect(relayUrl, this.timeouts.connectMs);
    const frame = '["EVENT",' + eventJson + "]";
    return runSession<string>(ws, this.timeouts.ackMs, "timeout after " + Math.round(this.timeouts.ackMs / 1000) + "s", frame, (parsed, resolve, reject) => {
      const kind = parsed[0];
      if (kind === "OK") {
        const id = typeof parsed[1] === "string" ? parsed[1] : "";
        if (parsed[2] === true) {
          resolve(id);
          return;
        }
        const msg = typeof parsed[3] === "string" ? parsed[3] : "";
        if (msg.toLowerCase().startsWith("duplicate")) {
          resolve(id);
          return;
        }
        reject(new Error("relay rejected event: " + msg));
        return;
      }
      if (kind === "NOTICE") {
        reject(new Error("relay NOTICE: " + String(parsed[1] ?? "")));
        return;
      }
      if (kind === "CLOSED") {
        reject(new Error("relay CLOSED: " + String(parsed[2] ?? parsed[1] ?? "")));
      }
      // AUTH and other frames are ignored for v1.
    });
  }

  async fetch(filterJson: string, relayUrl: string): Promise<string[]> {
    const ws = await connect(relayUrl, this.timeouts.connectMs);
    const subId = "mc-" + Array.from(crypto.getRandomValues(new Uint8Array(8))).map((b) => b.toString(16).padStart(2, "0")).join("");
    const frame = '["REQ",' + JSON.stringify(subId) + "," + filterJson + "]";
    const events: string[] = [];
    const result = await runSession<string[]>(
      ws,
      this.timeouts.fetchMs,
      "timeout after " + Math.round(this.timeouts.fetchMs / 1000) + "s",
      frame,
      (parsed, resolve, reject) => {
        const kind = parsed[0];
        if (kind === "EVENT" && parsed[1] === subId && parsed[2] && typeof parsed[2] === "object") {
          events.push(JSON.stringify(parsed[2]));
          return;
        }
        if (kind === "EOSE" && parsed[1] === subId) {
          try {
            ws.send(JSON.stringify(["CLOSE", subId]));
          } catch {
            /* ignore */
          }
          resolve(events);
          return;
        }
        if (kind === "CLOSED" && parsed[1] === subId) {
          if (events.length === 0) {
            reject(new Error("relay closed subscription: " + String(parsed[2] ?? "")));
          } else {
            resolve(events);
          }
        }
      },
    );
    return result;
  }
}
