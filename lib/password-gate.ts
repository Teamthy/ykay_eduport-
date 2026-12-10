import { jwtVerify } from "jose";

/**
 * The "change your password first" gate — the EDGE half.
 *
 * Accounts are created with a temporary password in several places (admission
 * creates the parent's, staff onboarding a teacher's, student provisioning the
 * child's) and every one sets `mustChangePassword`. Until this port the flag
 * only redirected PAGES: every `/api/*` route answered a session on a
 * temporary password, by cookie or by `Authorization: Bearer`.
 *
 * ── Two layers, and which one is the authority ─────────────────────────────
 *   1. lib/session.ts reads `User.mustChangePassword` from the DATABASE on
 *      every request and refuses the session (`getSession`, `requireRole`,
 *      `checkRole`, `requireModule`). That is the enforcement. It covers the
 *      cookie and the Bearer token alike and cannot be bypassed by choosing a
 *      transport, because it does not look at the transport.
 *   2. This module runs in middleware and reads only the token's claim. It
 *      exists to give the caller a clear `403 PASSWORD_CHANGE_REQUIRED` (and
 *      pages a redirect) instead of the bare 401 layer 1 produces. It is a
 *      courtesy, not a control: middleware cannot query the database.
 *
 * Pure / `jose`-only so it can sit in the edge bundle.
 */

/** Paths that stay open while a password change is pending. */
const ALLOWED_PREFIXES = [
  "/change-password",
  "/api/auth/change-password",
  "/api/auth/logout",
  "/api/auth/me",
  "/api/auth/whoami",
  "/api/auth/login",
  "/login",
  "/logout",
  "/_next",
  "/favicon.ico",
];

/** Where a user with a pending password change is sent. */
export const PASSWORD_CHANGE_PATH = "/change-password";

/**
 * Must this request be refused because the password has not been changed?
 *
 * Deliberately minimal: everything needed to COMPLETE the change stays open,
 * plus sign-out and the session probes. Every other page and API is refused.
 */
export function mustCompletePasswordChange(pathname: string): boolean {
  return !ALLOWED_PREFIXES.some(
    (prefix) => pathname === prefix || pathname.startsWith(`${prefix}/`),
  );
}

export type PasswordChangeClaim = {
  pending: boolean;
  /** Impersonation tokens are read-only and are never gated (see lib/session.ts). */
  impersonating: boolean;
};

/**
 * Read the pending-change claim out of a session token, without a database.
 * A forged token cannot get past signature verification; an unreadable token
 * is the auth layer's problem, not this gate's.
 */
export async function readPendingPasswordChange(params: {
  token: string;
  secret: Uint8Array;
}): Promise<PasswordChangeClaim> {
  try {
    const { payload } = await jwtVerify(params.token, params.secret, { algorithms: ["HS256"] });
    return {
      pending: payload.mustChangePassword === true,
      impersonating: typeof payload.impersonatedBy === "string",
    };
  } catch {
    return { pending: false, impersonating: false };
  }
}

/**
 * Pick the session token off a request, from EITHER transport — the cookie
 * (web) or `Authorization: Bearer` (mobile / API clients). Reading only the
 * cookie is exactly the bypass this gate was rebuilt to close.
 */
export function sessionTokenFrom(input: {
  cookieToken: string | null | undefined;
  authorization: string | null | undefined;
}): string | null {
  if (input.cookieToken) return input.cookieToken;
  const header = input.authorization || "";
  if (header.toLowerCase().startsWith("bearer ")) {
    const bearer = header.slice(7).trim();
    if (bearer) return bearer;
  }
  return null;
}

/** A refusal the caller can act on, for an API request. */
export const PASSWORD_CHANGE_REQUIRED = {
  error: "Set a new password before continuing.",
  code: "PASSWORD_CHANGE_REQUIRED",
} as const;
