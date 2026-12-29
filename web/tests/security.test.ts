import "fake-indexeddb/auto";
import { describe, expect, it } from "vitest";
import { encodePairingPayload, parsePairingPayload, parseIdentityInput, looksLikePairingPayload } from "../src/core/pairing";
import { parseIdentityKey, nsecEncode, npubEncode } from "../src/core/identity";
import { hexToBytes, bytesToHex } from "../src/core/hex";
import { encryptBackup, decryptBackup, BACKUP_FORMAT } from "../src/core/backup";
import { encryptVault, decryptVault } from "../src/core/vault";
import { PBKDF2_DEFAULT_ITERATIONS } from "../src/core/cryptoUtils";
import { operationToJSON } from "../src/core/op";

const vectors = JSON.parse(await import("node:fs").then((fs) => fs.readFileSync("../shared/vectors/vectors.json", "utf8")));
const K = vectors.keys[0];
const PRIV = hexToBytes(K.priv_hex)!;

describe("pairing payloads", () => {
  it("round-trips nsec and relay hints", () => {
    const entries = [
      { url: "wss://relay.example", read: true, write: true },
      { url: "wss://inbox.example", read: true, write: false },
    ];
    const payload = encodePairingPayload(entries, K.nsec);
    expect(payload.startsWith("markdowncity://pair/v1?")).toBe(true);
    expect(looksLikePairingPayload(payload)).toBe(true);
    const parsed = parsePairingPayload(payload);
    expect(parsed.nsec).toBe(K.nsec);
    expect(bytesToHex(parsed.privKey)).toBe(K.priv_hex);
    expect(parsed.relays).toEqual(entries);
  });

  it("accepts raw nsec/hex, nostr:nsec, bare queries, embedded tokens", () => {
    expect(bytesToHex(parseIdentityInput(K.nsec).privKey)).toBe(K.priv_hex);
    expect(bytesToHex(parseIdentityInput(K.priv_hex).privKey)).toBe(K.priv_hex);
    expect(bytesToHex(parseIdentityInput("nostr:" + K.nsec).privKey)).toBe(K.priv_hex);
    const bare = "nsec=" + encodeURIComponent(K.nsec) + "&relay=" + encodeURIComponent("wss://relay.example write");
    const fromBare = parseIdentityInput(bare);
    expect(fromBare.relays).toEqual([{ url: "wss://relay.example", read: false, write: true }]);
    const embedded = parseIdentityInput("my key is " + K.nsec + " ok");
    expect(bytesToHex(embedded.privKey)).toBe(K.priv_hex);
    expect(() => parsePairingPayload("not a key")).toThrow();
    expect(() => parseIdentityInput("nsec1invalid")).toThrow();
  });

  it("discards read-only relay hints and caps encoded relays at 10", () => {
    const payload = "markdowncity://pair/v1?nsec=" + encodeURIComponent(K.nsec) + "&relay=" + encodeURIComponent("wss://read.example read");
    expect(parsePairingPayload(payload).relays).toEqual([]);
    const many = Array.from({ length: 12 }, (_, i) => ({ url: "wss://r" + i + ".example", read: true, write: true }));
    const encoded = encodePairingPayload(many, K.nsec);
    expect(encoded.match(/relay=/g)?.length).toBe(10);
  });

  it("rejects invalid private keys", () => {
    expect(() => parseIdentityKey("00".repeat(32))).toThrow();
    expect(() => parseIdentityKey("ff".repeat(32))).toThrow();
    expect(() => parseIdentityKey("abc")).toThrow();
  });
});

describe("encrypted backup", () => {
  const op = {
    v: 1, op: "put", id: "0b6f0c0e-7a1e-4f1a-9a57-0e7a9f1e2b10", title: "T", body: "B", tags: ["x"],
    created_at: 1000, updated_at: 2000, device: "dev", op_id: "00000000000000000000000000000001",
  };
  const data = {
    format: "markdown-city-backup-data" as const,
    version: 1 as const,
    exportedAt: 123456,
    identity: { nsec: K.nsec },
    settings: { relays: "[]" },
    ops: [{
      note_id: op.id, op_id: op.op_id, rumor_id: "rumor1", op_json: operationToJSON(op as any),
      ts: 2000, rank: 0, device: "dev",
    }],
    note_meta: [],
    outbox: [],
  };

  it("round-trips with a passphrase and refuses wrong passphrase/tampering", async () => {
    expect(PBKDF2_DEFAULT_ITERATIONS).toBe(600000);
    const encrypted = await encryptBackup(data, "correct horse battery staple", 1000);
    const env = JSON.parse(encrypted);
    expect(env.format).toBe(BACKUP_FORMAT);
    expect(env.includesIdentity).toBe(true);
    expect(encrypted).not.toContain("Groceries");
    expect(encrypted).not.toContain(K.nsec);
    const decrypted = await decryptBackup(encrypted, "correct horse battery staple");
    expect(decrypted).toEqual(data);
    await expect(decryptBackup(encrypted, "wrong passphrase")).rejects.toThrow(/Wrong passphrase/);
    const tampered = { ...env, includesIdentity: true, createdAt: env.createdAt + 1 };
    await expect(decryptBackup(JSON.stringify(tampered), "correct horse battery staple")).rejects.toThrow(/Wrong passphrase/);
    const badCipher = { ...env, ciphertext: env.ciphertext.slice(0, -4) + "AAAA" };
    await expect(decryptBackup(JSON.stringify(badCipher), "correct horse battery staple")).rejects.toThrow();
    await expect(decryptBackup("not json", "x")).rejects.toThrow(/not valid JSON/);
    await expect(decryptBackup(JSON.stringify({ format: "other" }), "x")).rejects.toThrow(/Unrecognized/);
  });

  it("rejects malformed payloads before encryption is accepted", async () => {
    const bad = { ...data, ops: [{ note_id: 1 }] } as any;
    const encrypted = await encryptBackup(bad, "pass", 1000);
    await expect(decryptBackup(encrypted, "pass")).rejects.toThrow(/Backup ops are invalid/);
  });
});

describe("passphrase vault", () => {
  it("encrypts and decrypts identity secret; rejects wrong passphrase/tampering", async () => {
    const vault = await encryptVault(K.priv_hex, "unlock me", 1000);
    expect(vault).not.toContain(K.priv_hex);
    expect(await decryptVault(vault, "unlock me")).toBe(K.priv_hex);
    await expect(decryptVault(vault, "nope")).rejects.toThrow(/Wrong passphrase/);
    const env = JSON.parse(vault);
    env.ciphertext = env.ciphertext.slice(0, -4) + "AAAA";
    await expect(decryptVault(JSON.stringify(env), "unlock me")).rejects.toThrow();
    await expect(decryptVault("{}", "x")).rejects.toThrow(/Vault record is invalid/);
  });
});
