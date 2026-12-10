import { NextRequest } from "next/server";
import {
  buildICalendar,
  getPublicCalendar,
  requestHost,
  resolvePublicSchool,
} from "@/lib/public-school";

export const runtime = "nodejs";
export const dynamic = "force-dynamic";

/**
 * The same public calendar as an iCal feed, so parents can subscribe from
 * Google/Apple Calendar. Never exposes private scheduling.
 */
export async function GET(request: NextRequest) {
  const host = requestHost(request.headers);
  const school = await resolvePublicSchool(host);
  if (!school) return new Response("Calendar unavailable.", { status: 404 });

  const proto = request.headers.get("x-forwarded-proto")?.split(",")[0]?.trim() || "https";
  const origin = host ? `${proto}://${host}` : null;
  const body = buildICalendar({
    schoolId: school.id,
    calName: `${school.name} — Academic Calendar`,
    origin,
    calendar: await getPublicCalendar(school.id),
  });
  return new Response(body, {
    headers: {
      "Content-Type": "text/calendar; charset=utf-8",
      "Content-Disposition": 'inline; filename="academic-calendar.ics"',
      "Cache-Control": "public, max-age=3600",
    },
  });
}
