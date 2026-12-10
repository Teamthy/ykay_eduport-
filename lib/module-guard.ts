/**
 * Route-level module entitlement (ported from Famex `lib/module-guard.ts`,
 * adapted to multi-school EduPortal).
 *
 * Order is always auth → role → module: a route authenticates the caller the
 * way it already did, then asks `moduleGate(user.schoolId, key)` whether the
 * school is allowed to use that arm at all.
 *
 * Source of truth is `School.moduleOverrides`, written only by the platform
 * console (PATCH /api/super-admin/schools/[id]/modules). A key that is
 * explicitly `false` blocks the module; anything else (absent, null, true)
 * allows it. The older `School.modules` column is display-only and is NOT
 * consulted here, so no existing school loses access on deploy.
 *
 * Refusals:
 *   403 MODULE_DISABLED        — the platform switched the arm off for this school.
 *   503 ENTITLEMENT_UNAVAILABLE — the database could not tell us. Deliberately
 *                                not "allow": a disabled module must not come
 *                                back because the DB blipped.
 */
import { NextResponse } from "next/server";
import type { UserRole } from "@prisma/client";
import { requireRoleOr503, type SessionUser } from "@/lib/session";
import { prisma } from "@/lib/prisma";
import { MODULE_KEYS, type ModuleKey } from "@/lib/modules";
import { MODULE_LABELS } from "@/lib/module-catalog";

export { MODULE_LABELS };

export function isModuleKey(value: unknown): value is ModuleKey {
  return typeof value === "string" && (MODULE_KEYS as readonly string[]).includes(value);
}

/** Keep only well-formed `key: boolean` pairs for known module keys. */
export function parseModuleOverrides(raw: unknown): Partial<Record<ModuleKey, boolean>> {
  const out: Partial<Record<ModuleKey, boolean>> = {};
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) return out;
  for (const [key, value] of Object.entries(raw as Record<string, unknown>)) {
    if (isModuleKey(key) && typeof value === "boolean") out[key] = value;
  }
  return out;
}

/** Throws when the database cannot answer; callers turn that into a 503. */
export async function getModuleOverridesStrict(
  schoolId: string,
): Promise<Partial<Record<ModuleKey, boolean>>> {
  const school = await prisma.school.findUnique({
    where: { id: schoolId },
    select: { moduleOverrides: true },
  });
  return parseModuleOverrides(school?.moduleOverrides);
}

export function moduleDisabledResponse(moduleKey: ModuleKey): NextResponse {
  return NextResponse.json(
    {
      error: `${MODULE_LABELS[moduleKey]} is switched off for this school. Contact the platform team to turn it on.`,
      code: "MODULE_DISABLED",
      module: moduleKey,
    },
    { status: 403 },
  );
}

export function entitlementUnavailableResponse(): NextResponse {
  return NextResponse.json(
    {
      error: "Could not check what this school is licensed to use. Please try again.",
      code: "ENTITLEMENT_UNAVAILABLE",
    },
    { status: 503, headers: { "Retry-After": "5" } },
  );
}

/**
 * Returns the response to send when the module is unavailable, or null when
 * the caller may proceed.
 *
 *   const blocked = await moduleGate(user.schoolId, "fees");
 *   if (blocked) return blocked;
 */
export async function moduleGate(
  schoolId: string,
  moduleKey: ModuleKey,
): Promise<NextResponse | null> {
  let overrides: Partial<Record<ModuleKey, boolean>>;
  try {
    overrides = await getModuleOverridesStrict(schoolId);
  } catch {
    return entitlementUnavailableResponse();
  }
  return overrides[moduleKey] === false ? moduleDisabledResponse(moduleKey) : null;
}

export type ModuleGuardResult =
  { ok: true; user: SessionUser } | { ok: false; response: NextResponse };

/**
 * auth → role → module in one call, for routes ported from Famex:
 *
 *   const guard = await requireModule("gradebook", [UserRole.ADMIN]);
 *   if (!guard.ok) return guard.response;
 *
 * 401 without a session, 503 when identity or entitlement cannot be checked,
 * 403 MODULE_DISABLED when the platform switched the module off.
 */
export async function requireModule(
  moduleKey: ModuleKey,
  roles: readonly UserRole[],
): Promise<ModuleGuardResult> {
  const auth = await requireRoleOr503(roles);
  if (auth instanceof NextResponse) return { ok: false, response: auth };
  const blocked = await moduleGate(auth.schoolId, moduleKey);
  if (blocked) return { ok: false, response: blocked };
  return { ok: true, user: auth };
}
