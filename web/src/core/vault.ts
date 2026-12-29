import { randomBytes, utf8Decode } from "./hex";
import {
  PBKDF2_DEFAULT_ITERATIONS,
  aesGcmDecrypt,
  aesGcmEncrypt,
  base64ToBytes,
  bytesToBase64,
  deriveAesKey,
} from "./cryptoUtils";

export const VAULT_FORMAT = "markdown-city-vault";
export const VAULT_VERSION = 1;
export const VAULT_MIN_ITERATIONS = 1000;
export const VAULT_MAX_ITERATIONS = 10_000_000;

interface VaultEnvelope {
  format: string;
  version: number;
  kdf: { name: string; iterations: number; salt: string };
  cipher: { name: string; nonce: string };
  ciphertext: string;
}

function vaultAAD(env: Omit<VaultEnvelope, "ciphertext">): Uint8Array {
  const canonical =
    '{"format":' + JSON.stringify(env.format) +
    ',"version":' + env.version +
    ',"kdf":{"name":' + JSON.stringify(env.kdf.name) +
    ',"iterations":' + env.kdf.iterations +
    ',"salt":' + JSON.stringify(env.kdf.salt) +
    '},"cipher":{"name":' + JSON.stringify(env.cipher.name) +
    ',"nonce":' + JSON.stringify(env.cipher.nonce) + "}}";
  return new TextEncoder().encode(canonical);
}

export async function encryptVault(secretHex: string, passphrase: string, iterations: number = PBKDF2_DEFAULT_ITERATIONS): Promise<string> {
  if (!passphrase) throw new Error("a passphrase is required");
  if (!Number.isSafeInteger(iterations) || iterations < VAULT_MIN_ITERATIONS || iterations > VAULT_MAX_ITERATIONS) throw new Error("vault KDF iterations out of range");
  const salt = randomBytes(16);
  const nonce = randomBytes(12);
  const key = await deriveAesKey(passphrase, salt, iterations);
  const header: Omit<VaultEnvelope, "ciphertext"> = {
    format: VAULT_FORMAT,
    version: VAULT_VERSION,
    kdf: { name: "PBKDF2-SHA-256", iterations, salt: bytesToBase64(salt) },
    cipher: { name: "AES-GCM-256", nonce: bytesToBase64(nonce) },
  };
  const ciphertext = await aesGcmEncrypt(key, nonce, new TextEncoder().encode(secretHex), vaultAAD(header));
  const env: VaultEnvelope = { ...header, ciphertext: bytesToBase64(ciphertext) };
  return JSON.stringify(env);
}

export async function decryptVault(json: string, passphrase: string): Promise<string> {
  let parsed: unknown;
  try {
    parsed = JSON.parse(json);
  } catch {
    throw new Error("Vault record is invalid");
  }
  if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) throw new Error("Vault record is invalid");
  const env = parsed as Record<string, unknown>;
  if (env.format !== VAULT_FORMAT || env.version !== VAULT_VERSION) throw new Error("Vault record is invalid");
  const kdf = env.kdf as Record<string, unknown> | undefined;
  const cipher = env.cipher as Record<string, unknown> | undefined;
  if (!kdf || kdf.name !== "PBKDF2-SHA-256" || typeof kdf.iterations !== "number" || typeof kdf.salt !== "string") throw new Error("Vault record is invalid");
  if (!Number.isSafeInteger(kdf.iterations) || kdf.iterations < VAULT_MIN_ITERATIONS || kdf.iterations > VAULT_MAX_ITERATIONS) throw new Error("Vault record is invalid");
  if (!cipher || cipher.name !== "AES-GCM-256" || typeof cipher.nonce !== "string") throw new Error("Vault record is invalid");
  if (typeof env.ciphertext !== "string") throw new Error("Vault record is invalid");
  const salt = base64ToBytes(kdf.salt);
  const nonce = base64ToBytes(cipher.nonce);
  const ciphertext = base64ToBytes(env.ciphertext);
  if (!salt || salt.length !== 16 || !nonce || nonce.length !== 12 || !ciphertext || ciphertext.length < 16) throw new Error("Vault record is invalid");
  const header: Omit<VaultEnvelope, "ciphertext"> = {
    format: VAULT_FORMAT,
    version: VAULT_VERSION,
    kdf: { name: "PBKDF2-SHA-256", iterations: kdf.iterations, salt: kdf.salt },
    cipher: { name: "AES-GCM-256", nonce: cipher.nonce },
  };
  let key: CryptoKey;
  try {
    key = await deriveAesKey(passphrase, salt, kdf.iterations);
  } catch {
    throw new Error("Could not unlock vault");
  }
  let plain: Uint8Array;
  try {
    plain = await aesGcmDecrypt(key, nonce, ciphertext, vaultAAD(header));
  } catch {
    throw new Error("Wrong passphrase");
  }
  return utf8Decode(plain);
}
