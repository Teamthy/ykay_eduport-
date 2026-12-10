/**
 * Purpose-derived keys.
 *
 * AUTH_SECRET signs the session JWT. It must not ALSO be the MFA-secret
 * encryption key, the offline-packet signing key, or the shared secret
 * middleware POSTs to the forensics endpoint on every denied request — one
 * leak (a proxy log line, say) would then be a leak of all of them at once,
 * including the ability to mint any user's session.
 *
 * Each purpose gets its own key, derived from AUTH_SECRET with HKDF-SHA256 and
 * a purpose label. Knowing one derived key reveals nothing about the others
 * or about AUTH_SECRET itself.
 *
 * Node-only (uses node:crypto). Middleware needs the internal-event secret in
 * the edge runtime; lib/internal-event-secret.ts derives the SAME value with
 * Web Crypto, and tests/lib/derived-keys.test.ts pins that the two agree.
 */
import { hkdfSync } from "node:crypto";

/** HKDF `info` labels. Changing one invalidates everything made with it. */
export const KEY_PURPOSE = {
  internalEvent: "eduportal:internal-event:v1",
  mfaSecret: "eduportal:mfa-secret-encryption:v1",
  mfaChallenge: "eduportal:mfa-challenge-signing:v1",
  offlinePacket: "eduportal:offline-packet-signing:v1",
} as const;

export type KeyPurpose = (typeof KEY_PURPOSE)[keyof typeof KEY_PURPOSE];

function authSecret(): string {
  const value = process.env.AUTH_SECRET;
  if (!value || value.length < 32) {
    throw new Error("AUTH_SECRET must be at least 32 characters.");
  }
  return value;
}

/** 32 bytes derived from AUTH_SECRET for one purpose. Throws if it is unusable. */
export function deriveKey(purpose: KeyPurpose): Buffer {
  return Buffer.from(hkdfSync("sha256", authSecret(), new Uint8Array(0), purpose, 32));
}

/**
 * The shared secret between middleware and /api/internal/security-event.
 * INTERNAL_EVENT_SECRET when the operator set one (16+ chars), otherwise a
 * value derived from AUTH_SECRET — never AUTH_SECRET itself.
 */
export function internalEventSecret(): string | null {
  const configured = process.env.INTERNAL_EVENT_SECRET;
  if (configured && configured.length >= 16) return configured;
  try {
    return deriveKey(KEY_PURPOSE.internalEvent).toString("hex");
  } catch {
    return null;
  }
}
