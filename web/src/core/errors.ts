export class WireError extends Error {
  constructor(message: string) {
    super("wire error: " + message);
    this.name = "WireError";
  }
}

export class StoreError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "StoreError";
  }
}

export function errorMessage(err: unknown): string {
  if (err instanceof Error) return err.message;
  return String(err);
}
