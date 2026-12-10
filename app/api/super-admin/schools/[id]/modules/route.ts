import { NextRequest, NextResponse } from "next/server";
import { Prisma } from "@prisma/client";
import { z } from "zod";
import { prisma } from "@/lib/prisma";
import { getClientIp } from "@/lib/requests";
import { assertNotImpersonating, requireRoleOr503 } from "@/lib/session";
import { ENFORCED_MODULES } from "@/lib/module-catalog";
import { MODULE_LABELS, parseModuleOverrides } from "@/lib/module-guard";

export const dynamic = "force-dynamic";

const Body = z.object({
  module: z.enum(ENFORCED_MODULES),
  enabled: z.boolean(),
});

/**
 * PATCH /api/super-admin/schools/[id]/modules — switch one module on or off
 * for one school. This is the only writer of School.moduleOverrides, which
 * requireModule()/moduleGate() enforce on the module's API routes.
 *
 * The write is a single JSONB merge in SQL, so two operators flipping
 * different modules at the same moment cannot overwrite each other.
 */
export async function PATCH(request: NextRequest, context: { params: Promise<{ id: string }> }) {
  const auth = await requireRoleOr503(["SUPER_ADMIN"]);
  if (auth instanceof NextResponse) return auth;
  const impersonationBlock = assertNotImpersonating(auth);
  if (impersonationBlock) return impersonationBlock;

  const { id } = await context.params;
  const parsed = Body.safeParse(await request.json().catch(() => null));
  if (!parsed.success) {
    return NextResponse.json({ error: "Choose a module and whether it is on." }, { status: 400 });
  }
  const { module, enabled } = parsed.data;

  const rows = await prisma.$queryRaw<Array<{ moduleOverrides: Prisma.JsonValue }>>`
    UPDATE "School"
       SET "moduleOverrides" = COALESCE("moduleOverrides", '{}'::jsonb)
                               || jsonb_build_object(${module}::text, ${enabled}::boolean),
           "updatedAt" = NOW()
     WHERE "id" = ${id}
     RETURNING "moduleOverrides"`;
  if (rows.length === 0) {
    return NextResponse.json({ error: "School not found." }, { status: 404 });
  }

  await prisma.auditLog.create({
    data: {
      schoolId: id,
      actorUserId: auth.id,
      action: enabled ? "SUPER_ADMIN_MODULE_ENABLED" : "SUPER_ADMIN_MODULE_DISABLED",
      entityType: "School",
      entityId: id,
      metadata: { module },
      ipAddress: getClientIp(request),
    },
  });

  return NextResponse.json({
    ok: true,
    message: `${MODULE_LABELS[module]} ${enabled ? "switched on" : "switched off"}.`,
    moduleOverrides: parseModuleOverrides(rows[0]?.moduleOverrides),
  });
}
