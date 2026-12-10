import { beforeEach, describe, expect, it, vi } from "vitest";
import { mockPrisma } from "../setup";
import { moduleGate, parseModuleOverrides } from "@/lib/module-guard";
import { ENFORCED_MODULES } from "@/lib/module-catalog";
import { MODULE_KEYS } from "@/lib/modules";

/**
 * Per-school module switches (ported from Famex). The platform console writes
 * School.moduleOverrides; moduleGate() enforces it on the module's routes.
 */

const superAdmin = { id: "u_super", schoolId: "school_platform", role: "SUPER_ADMIN" };
let sessionUser: Record<string, unknown> | null = superAdmin;

vi.mock("@/lib/session", async () => {
  const { NextResponse } = await import("next/server");
  return {
    requireRoleOr503: vi.fn(async () =>
      sessionUser ? sessionUser : NextResponse.json({ error: "Unauthorized" }, { status: 401 }),
    ),
    requireRole: vi.fn(async () => sessionUser),
    assertNotImpersonating: vi.fn(() => null),
  };
});

describe("moduleGate", () => {
  beforeEach(() => vi.clearAllMocks());

  it("allows a school with no overrides (no school loses access on deploy)", async () => {
    mockPrisma.school.findUnique.mockResolvedValue({ moduleOverrides: null });
    expect(await moduleGate("school_1", "fees")).toBeNull();
  });

  it("allows modules that are absent or true", async () => {
    mockPrisma.school.findUnique.mockResolvedValue({ moduleOverrides: { fees: true } });
    expect(await moduleGate("school_1", "fees")).toBeNull();
    expect(await moduleGate("school_1", "budgets")).toBeNull();
  });

  it("refuses with 403 MODULE_DISABLED when the platform switched it off", async () => {
    mockPrisma.school.findUnique.mockResolvedValue({ moduleOverrides: { fees: false } });
    const res = await moduleGate("school_1", "fees");
    expect(res?.status).toBe(403);
    expect(await res?.json()).toMatchObject({ code: "MODULE_DISABLED", module: "fees" });
    expect(mockPrisma.school.findUnique).toHaveBeenCalledWith(
      expect.objectContaining({ where: { id: "school_1" } }),
    );
  });

  it("fails closed with 503 when the database cannot answer", async () => {
    mockPrisma.school.findUnique.mockRejectedValue(new Error("db down"));
    const res = await moduleGate("school_1", "fees");
    expect(res?.status).toBe(503);
    expect(await res?.json()).toMatchObject({ code: "ENTITLEMENT_UNAVAILABLE" });
  });

  it("ignores junk in the stored JSON", () => {
    expect(parseModuleOverrides({ fees: "false", nope: false, news: false })).toEqual({
      news: false,
    });
    expect(parseModuleOverrides([false])).toEqual({});
  });

  it("only offers switches for known module keys", () => {
    for (const key of ENFORCED_MODULES) expect(MODULE_KEYS).toContain(key);
  });
});

describe("a gated route", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    sessionUser = { id: "u_admin", schoolId: "school_1", role: "ADMIN" };
  });

  it("returns 403 before touching data when the module is off", async () => {
    mockPrisma.school.findUnique.mockResolvedValue({ moduleOverrides: { budgets: false } });
    const { GET } = await import("@/app/api/admin/budgets/route");
    const res = await GET();
    expect(res.status).toBe(403);
    expect((await res.json()).code).toBe("MODULE_DISABLED");
  });
});

describe("PATCH /api/super-admin/schools/[id]/modules", () => {
  const params = { params: Promise.resolve({ id: "school_1" }) };
  const req = (body: unknown) => ({ json: async () => body, headers: new Headers() }) as never;

  beforeEach(() => {
    vi.clearAllMocks();
    sessionUser = superAdmin;
  });

  it("merges one key atomically and audits the change", async () => {
    mockPrisma.$queryRaw.mockResolvedValue([{ moduleOverrides: { fees: false, news: true } }]);
    const { PATCH } = await import("@/app/api/super-admin/schools/[id]/modules/route");
    const res = await PATCH(req({ module: "fees", enabled: false }), params);
    expect(res.status).toBe(200);
    expect((await res.json()).moduleOverrides).toEqual({ fees: false, news: true });
    expect(mockPrisma.$queryRaw).toHaveBeenCalledTimes(1);
    expect(mockPrisma.auditLog.create).toHaveBeenCalledWith({
      data: expect.objectContaining({
        schoolId: "school_1",
        actorUserId: "u_super",
        action: "SUPER_ADMIN_MODULE_DISABLED",
        metadata: { module: "fees" },
      }),
    });
  });

  it("404s for an unknown school without auditing", async () => {
    mockPrisma.$queryRaw.mockResolvedValue([]);
    const { PATCH } = await import("@/app/api/super-admin/schools/[id]/modules/route");
    const res = await PATCH(req({ module: "fees", enabled: true }), params);
    expect(res.status).toBe(404);
    expect(mockPrisma.auditLog.create).not.toHaveBeenCalled();
  });

  it("rejects modules that have no enforcement behind them", async () => {
    const { PATCH } = await import("@/app/api/super-admin/schools/[id]/modules/route");
    const res = await PATCH(req({ module: "it_education", enabled: false }), params);
    expect(res.status).toBe(400);
    expect(mockPrisma.$queryRaw).not.toHaveBeenCalled();
  });

  it("refuses anyone who is not a platform super admin", async () => {
    sessionUser = null;
    const { PATCH } = await import("@/app/api/super-admin/schools/[id]/modules/route");
    const res = await PATCH(req({ module: "fees", enabled: false }), params);
    expect(res.status).toBe(401);
    expect(mockPrisma.$queryRaw).not.toHaveBeenCalled();
  });
});
