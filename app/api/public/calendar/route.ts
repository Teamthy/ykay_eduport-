import { NextRequest, NextResponse } from "next/server";
import { getPublicCalendar, requestHost, resolvePublicSchool } from "@/lib/public-school";

export const runtime = "nodejs";
export const dynamic = "force-dynamic";

/** Public academic calendar for the school this host belongs to. */
export async function GET(request: NextRequest) {
  const school = await resolvePublicSchool(requestHost(request.headers));
  if (!school) return NextResponse.json({ session: null, terms: [], events: [] });
  return NextResponse.json(await getPublicCalendar(school.id), {
    headers: { "Cache-Control": "public, max-age=300" },
  });
}
