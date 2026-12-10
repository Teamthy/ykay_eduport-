/**
 * Cross-site write guard, as a pure function so middleware stays small and the
 * rules can be unit-tested without a request.
 *
 * A browser attaches `Origin` to every cross-origin request and to every
 * same-origin POST/PUT/PATCH/DELETE, and page script cannot forge it. So for a
 * state-changing API request:
 *
 *   • `Authorization: Bearer` → allowed. A bearer token is not an ambient
 *     credential: another site cannot make a browser attach it. (Mobile.)
 *   • Provider webhooks and the jobs/internal endpoints → allowed by path.
 *     They authenticate with a signature or a shared secret, never a cookie
 *     we should trust, and a provider's headers are not ours to assume.
 *   • Origin present → it must be THIS host (every tenant subdomain and custom
 *     domain is same-origin with itself, so multi-school needs no list), or an
 *     origin on the CORS allowlist (NEXT_PUBLIC_SITE_URL + CORS_EXTRA_ORIGINS).
 *   • Origin absent, and no session cookie either → allowed. There is no
 *     ambient credential to abuse (the native app's sign-in, a health probe).
 *   • Origin absent WITH a session cookie → refused. No browser sends a
 *     cookie-authenticated write without an Origin, so this is a script
 *     replaying a cookie; it should use a Bearer token. The isolated localhost
 *     E2E runtime (E2E_TEST_MODE, which lib/env.ts refuses on a public
 *     deployment) is exempt, because Playwright's API client is such a script.
 */
const UNSAFE_METHODS = new Set(["POST", "PUT", "PATCH", "DELETE"]);

/** Signature- or secret-authenticated machine endpoints. */
const EXEMPT_PREFIXES = [
  "/api/payments/paystack/webhook",
  "/api/webhooks/",
  "/api/jobs/",
  "/api/internal/",
];

export const CROSS_SITE_REQUEST_REFUSED = {
  error: "This request came from another site and was refused.",
  code: "CROSS_SITE_REQUEST",
} as const;

function hostOf(origin: string): string | null {
  try {
    return new URL(origin).host.toLowerCase();
  } catch {
    return null;
  }
}

function isLoopback(origin: string): boolean {
  try {
    const { hostname } = new URL(origin);
    return hostname === "localhost" || hostname === "127.0.0.1" || hostname === "[::1]";
  } catch {
    return false;
  }
}

export function isCrossSiteExemptPath(pathname: string): boolean {
  return EXEMPT_PREFIXES.some((prefix) => pathname.startsWith(prefix));
}

export function crossSiteWriteRefusal(input: {
  method: string;
  pathname: string;
  origin: string | null;
  /** Every name the request was addressed to (Host, X-Forwarded-Host, URL host). */
  hosts: Array<string | null | undefined>;
  secFetchSite: string | null;
  authorization: string | null;
  /** Whether the request carries the session cookie. */
  hasSessionCookie: boolean;
  /** What lib/cors.ts resolved for this Origin; equals `origin` when allowlisted. */
  allowedOrigin: string;
  isProduction?: boolean;
  /** Isolated localhost E2E runtime (see lib/env.ts). */
  e2eTestMode?: boolean;
}): typeof CROSS_SITE_REQUEST_REFUSED | null {
  if (!UNSAFE_METHODS.has(input.method.toUpperCase())) return null;
  if (isCrossSiteExemptPath(input.pathname)) return null;
  if ((input.authorization || "").toLowerCase().startsWith("bearer ")) return null;

  const origin = input.origin?.trim();
  if (!origin || origin === "null") {
    // An explicit "this is cross-site" from the browser is always refused.
    if (input.secFetchSite?.toLowerCase() === "cross-site") return CROSS_SITE_REQUEST_REFUSED;
    // `Origin: null` is a sandboxed frame / data: URL — a browser, and not ours.
    if (origin === "null") return CROSS_SITE_REQUEST_REFUSED;
    if (!input.hasSessionCookie) return null;
    if (input.e2eTestMode) return null;
    return CROSS_SITE_REQUEST_REFUSED;
  }

  // Same origin: the page that sent this is served by the host it is calling.
  const originHost = hostOf(origin);
  if (originHost) {
    for (const candidate of input.hosts) {
      const host = candidate?.split(",")[0]?.trim().toLowerCase();
      if (host && host === originHost) return null;
    }
  }

  // An origin the deployment explicitly trusts (exact match, see lib/cors.ts).
  if (input.allowedOrigin === origin) return null;

  // Local development: the Expo web build and Metro's proxy live on other
  // localhost ports. Never in production.
  const isProduction = input.isProduction ?? process.env.NODE_ENV === "production";
  if (!isProduction && isLoopback(origin)) return null;

  return CROSS_SITE_REQUEST_REFUSED;
}
