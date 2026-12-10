/**
 * Public, unauthenticated school information: the academic calendar (term
 * dates + published public news) and the staff directory. Ported from Famex,
 * made multi-school: every query is scoped to the school resolved from the
 * request host, and the pages read this module directly instead of fetching
 * their own API through one global site URL (which would show the default
 * school's data on every tenant's domain).
 *
 * Privacy: only directory-safe staff fields (name, role label, photo,
 * subjects, class) and PUBLIC-audience published news are ever returned.
 */
import { prisma } from "@/lib/prisma";
import { resolveTenantFromHost } from "@/lib/tenant";

export type PublicSchool = { id: string; name: string };

export async function resolvePublicSchool(host: string | null): Promise<PublicSchool | null> {
  const { tenant } = await resolveTenantFromHost(host);
  return tenant ? { id: tenant.id, name: tenant.name } : null;
}

/** Host as the client addressed it, honouring the proxy's forwarded host. */
export function requestHost(h: { get(_name: string): string | null }): string | null {
  return h.get("x-forwarded-host") || h.get("host");
}

export type PublicCalendar = {
  session: string | null;
  terms: Array<{ name: string; startsAt: string | null; endsAt: string | null }>;
  events: Array<{
    id: string;
    title: string;
    slug: string;
    date: string;
    category: string;
    link: string;
  }>;
};

const EMPTY_CALENDAR: PublicCalendar = { session: null, terms: [], events: [] };

export async function getPublicCalendar(schoolId: string): Promise<PublicCalendar> {
  const currentSession = await prisma.academicSession.findFirst({
    where: { schoolId, isCurrent: true },
    select: { id: true, label: true },
  });
  if (!currentSession) return EMPTY_CALENDAR;

  const terms = await prisma.term.findMany({
    where: { schoolId, sessionId: currentSession.id },
    select: { label: true, startsOn: true, endsOn: true },
    orderBy: { index: "asc" },
  });

  const events = await prisma.newsPost.findMany({
    where: {
      schoolId,
      isPublished: true,
      audience: "PUBLIC",
      publishedAt: {
        gte: terms[0]?.startsOn ?? new Date(Date.now() - 30 * 86_400_000),
        lte: terms[terms.length - 1]?.endsOn ?? new Date(Date.now() + 365 * 86_400_000),
      },
    },
    select: { id: true, title: true, slug: true, publishedAt: true, category: true },
    orderBy: { publishedAt: "asc" },
    take: 200,
  });

  return {
    session: currentSession.label,
    terms: terms.map((t) => ({
      name: t.label,
      startsAt: t.startsOn?.toISOString() ?? null,
      endsAt: t.endsOn?.toISOString() ?? null,
    })),
    // The query bounds publishedAt, so it is set; the guard keeps the type honest.
    events: events.flatMap((e) =>
      e.publishedAt
        ? [
            {
              id: e.id,
              title: e.title,
              slug: e.slug,
              date: e.publishedAt.toISOString(),
              category: e.category,
              link: `/news-events/${e.slug}`,
            },
          ]
        : [],
    ),
  };
}

export type PublicStaffMember = {
  id: string;
  name: string;
  title: string;
  photoUrl: string | null;
  subjects: string[];
  className: string | null;
};

export async function getPublicStaff(schoolId: string): Promise<PublicStaffMember[]> {
  const teachers = await prisma.teacherProfile.findMany({
    where: { schoolId, isActive: true },
    select: {
      id: true,
      displayName: true,
      roleLabel: true,
      photoUrl: true,
      classAssignments: {
        take: 1,
        select: { classroom: { select: { displayName: true } }, subjectName: true },
      },
      gradebooks: { take: 4, select: { subjectName: true } },
    },
    orderBy: { displayName: "asc" },
    take: 100,
  });
  return teachers.map((t) => {
    const subjects = new Set<string>();
    for (const c of t.classAssignments) if (c.subjectName) subjects.add(c.subjectName);
    for (const g of t.gradebooks) if (g.subjectName) subjects.add(g.subjectName);
    return {
      id: t.id,
      name: t.displayName,
      title: t.roleLabel || "Teaching Staff",
      photoUrl: t.photoUrl || null,
      subjects: Array.from(subjects),
      className: t.classAssignments[0]?.classroom.displayName || null,
    };
  });
}

// ── iCalendar ────────────────────────────────────────────────────────────────

function escapeIcsText(value: string): string {
  return value
    .replace(/\\/g, "\\\\")
    .replace(/;/g, "\;")
    .replace(/,/g, "\\,")
    .replace(/\r?\n/g, "\\n");
}

function formatIcsDate(date: Date): string {
  const y = date.getUTCFullYear();
  const m = String(date.getUTCMonth() + 1).padStart(2, "0");
  const d = String(date.getUTCDate()).padStart(2, "0");
  return `${y}${m}${d}`;
}

function formatIcsTimestamp(date: Date): string {
  return date
    .toISOString()
    .replace(/[-:]/g, "")
    .replace(/\.\d{3}Z$/, "Z");
}

function addUtcDays(date: Date, days: number): Date {
  return new Date(date.getTime() + days * 86_400_000);
}

function slugPart(value: string): string {
  return value.replace(/[^A-Za-z0-9]+/g, "-").toLowerCase();
}

/**
 * Build the VCALENDAR document. Pure so tests can pin the format: all-day
 * DTEND is exclusive in iCalendar, so a term ending 12 Dec emits DTEND 13 Dec
 * or every calendar app shows it finishing a day early. UIDs include the
 * school id so two schools' feeds never collide in a parent's calendar, and
 * event URLs are absolute (calendar apps cannot resolve a relative path).
 */
export function buildICalendar(input: {
  schoolId: string;
  calName: string;
  origin: string | null;
  calendar: PublicCalendar;
  now?: Date;
}): string {
  const stamp = formatIcsTimestamp(input.now ?? new Date());
  const session = input.calendar.session ?? "";
  const lines: string[] = [
    "BEGIN:VCALENDAR",
    "VERSION:2.0",
    "PRODID:-//EduPortal//Public Academic Calendar//EN",
    "CALSCALE:GREGORIAN",
    "METHOD:PUBLISH",
    `X-WR-CALNAME:${escapeIcsText(input.calName)}`,
  ];

  for (const term of input.calendar.terms) {
    if (!term.startsAt || !term.endsAt) continue;
    lines.push(
      "BEGIN:VEVENT",
      `UID:term-${slugPart(term.name)}-${slugPart(session)}-${input.schoolId}@eduportal`,
      `DTSTAMP:${stamp}`,
      `DTSTART;VALUE=DATE:${formatIcsDate(new Date(term.startsAt))}`,
      `DTEND;VALUE=DATE:${formatIcsDate(addUtcDays(new Date(term.endsAt), 1))}`,
      `SUMMARY:${escapeIcsText(session ? `${term.name} (${session})` : term.name)}`,
      "END:VEVENT",
    );
  }

  for (const event of input.calendar.events) {
    const date = new Date(event.date);
    lines.push(
      "BEGIN:VEVENT",
      `UID:event-${event.id}@eduportal`,
      `DTSTAMP:${stamp}`,
      `DTSTART;VALUE=DATE:${formatIcsDate(date)}`,
      `DTEND;VALUE=DATE:${formatIcsDate(addUtcDays(date, 1))}`,
      `SUMMARY:${escapeIcsText(event.title)}`,
      ...(input.origin ? [`URL:${input.origin}${event.link}`] : []),
      "END:VEVENT",
    );
  }

  lines.push("END:VCALENDAR");
  return lines.join("\r\n") + "\r\n";
}
