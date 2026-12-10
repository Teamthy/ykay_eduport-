process.env.AUTH_SECRET = "test-secret-that-is-at-least-32-characters-long-for-testing";

import bcrypt from "bcryptjs";
import { jwtVerify } from "jose";
import { NextRequest } from "next/server";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { mockPrisma } from "../setup";
import { encryptSecret, totpCode } from "@/lib/mfa";
import { signMfaChallenge, verifyMfaChallenge } from "@/lib/session";

/**
 * Two-step sign-in, ported from Famex in EduPortal form:
 *   password → challenge (no session) → code → session carrying the mfa claim.
 */

vi.mock("@/lib/rate-limit", () => ({
  enforceRateLimit: vi.fn(async () => ({ success: true, retryAfterSeconds: 0 })),
  checkRateLimit: vi.fn(async () => ({ success: true, retryAfterSeconds: 0 })),
}));
vi.mock("@/lib/forensics", () => ({
  recordSecurityEvent: vi.fn(),
  getUserAgent: vi.fn(() => "test-agent"),
}));
vi.mock("@/lib/tenant", () => ({
  resolveTenantFromHost: vi.fn(async () => ({ tenant: { id: "school_1" }, matched: true })),
}));

const SECRET = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ";
const passwordHash = bcrypt.hashSync("correct-horse", 4);

function account(overrides: Record<string, unknown> = {}) {
  return {
    id: "u_1",
    schoolId: "school_1",
    role: "BURSAR",
    name: "Bola Bursar",
    email: "bursar@school.test",
    passwordHash,
    isActive: true,
    isSuspended: false,
    mustChangePassword: false,
    tokenVersion: 3,
    mfaEnabled: true,
    mfaSecretEncrypted: encryptSecret(SECRET),
    ...overrides,
  };
}

function post(path: string, body: unknown) {
  return new NextRequest(`http://localhost:3000${path}`, {
    method: "POST",
    headers: { "content-type": "application/json", host: "localhost:3000" },
    body: JSON.stringify(body),
  });
}

async function sessionClaims(setCookie: string | null) {
  const token = setCookie?.match(/ykay_session=([^;]+)/)?.[1];
  expect(token).toBeTruthy();
  const { payload } = await jwtVerify(token!, new TextEncoder().encode(process.env.AUTH_SECRET!));
  return payload;
}

beforeEach(() => {
  vi.clearAllMocks();
  mockPrisma.idempotencyRecord.create.mockResolvedValue({});
});

describe("POST /api/auth/login with two-step verification", () => {
  it("returns a challenge and no session for an enrolled account", async () => {
    mockPrisma.user.findFirst.mockResolvedValue(account());
    const { POST } = await import("@/app/api/auth/login/route");
    const res = await POST(
      post("/api/auth/login", { email: "bursar@school.test", password: "correct-horse" }),
    );
    expect(res.status).toBe(200);
    const body = await res.json();
    expect(body).toMatchObject({ mfaRequired: true });
    expect(res.headers.get("set-cookie")).toBeNull();
    expect(await verifyMfaChallenge(body.challenge)).toEqual({ userId: "u_1", tokenVersion: 3 });
    expect(mockPrisma.auditLog.create).not.toHaveBeenCalled();
  });

  it("still signs in directly when no factor is enrolled", async () => {
    mockPrisma.user.findFirst.mockResolvedValue(
      account({ mfaEnabled: false, mfaSecretEncrypted: null }),
    );
    const { POST } = await import("@/app/api/auth/login/route");
    const res = await POST(
      post("/api/auth/login", { email: "bursar@school.test", password: "correct-horse" }),
    );
    expect(res.status).toBe(200);
    expect((await sessionClaims(res.headers.get("set-cookie"))).mfa).toBeUndefined();
  });
});

describe("POST /api/auth/mfa/verify", () => {
  it("exchanges challenge + live code for a session that carries the mfa claim", async () => {
    mockPrisma.user.findUnique.mockResolvedValue(account());
    const challenge = await signMfaChallenge({ userId: "u_1", tokenVersion: 3 });
    const { POST } = await import("@/app/api/auth/mfa/verify/route");
    const res = await POST(
      post("/api/auth/mfa/verify", { challenge, code: totpCode(SECRET, Date.now()) }),
    );
    expect(res.status).toBe(200);
    const claims = await sessionClaims(res.headers.get("set-cookie"));
    expect(claims).toMatchObject({ mfa: true, tokenVersion: 3, schoolId: "school_1" });
  });

  it("rejects a challenge issued before a password reset / sign-out-everywhere", async () => {
    mockPrisma.user.findUnique.mockResolvedValue(account({ tokenVersion: 4 }));
    const challenge = await signMfaChallenge({ userId: "u_1", tokenVersion: 3 });
    const { POST } = await import("@/app/api/auth/mfa/verify/route");
    const res = await POST(
      post("/api/auth/mfa/verify", { challenge, code: totpCode(SECRET, Date.now()) }),
    );
    expect(res.status).toBe(401);
    expect(res.headers.get("set-cookie")).toBeNull();
  });

  it("rejects a wrong code", async () => {
    mockPrisma.user.findUnique.mockResolvedValue(account());
    const challenge = await signMfaChallenge({ userId: "u_1", tokenVersion: 3 });
    mockPrisma.mfaRecoveryCode.findFirst.mockResolvedValue(null);
    const { POST } = await import("@/app/api/auth/mfa/verify/route");
    const res = await POST(
      post("/api/auth/mfa/verify", {
        challenge,
        code: "000000" === totpCode(SECRET, Date.now()) ? "111111" : "000000",
      }),
    );
    expect(res.status).toBe(401);
  });

  it("does not accept a session token as a challenge", async () => {
    const { signSession } = await import("@/lib/session");
    const sessionToken = await signSession({
      id: "u_1",
      schoolId: "school_1",
      role: "BURSAR",
      name: "x",
      email: "x@y.z",
    } as never);
    const { POST } = await import("@/app/api/auth/mfa/verify/route");
    const res = await POST(
      post("/api/auth/mfa/verify", { challenge: sessionToken, code: "123456" }),
    );
    expect(res.status).toBe(401);
  });
});
