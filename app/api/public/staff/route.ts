import { NextRequest, NextResponse } from "next/server";
import { getPublicStaff, requestHost, resolvePublicSchool } from "@/lib/public-school";

export const runtime = "nodejs";
export const dynamic = "force-dynamic";

/**
 * Public staff directory for the school this host belongs to. Directory-safe
 * fields only: never phone, e-mail or address.
 */
export async function GET(request: NextRequest) {
  const school = await resolvePublicSchool(requestHost(request.headers));
  if (!school) return NextResponse.json({ staff: [] });
  return NextResponse.json(
    { staff: await getPublicStaff(school.id) },
    { headers: { "Cache-Control": "public, max-age=300" } },
  );
}
