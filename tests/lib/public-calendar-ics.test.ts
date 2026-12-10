import { beforeEach, describe, expect, it, vi } from "vitest";
import { mockPrisma } from "../setup";
import { buildICalendar, getPublicCalendar, getPublicStaff } from "@/lib/public-school";

/**
 * Public calendar + iCal feed + staff directory (ported from Famex, made
 * multi-school). Parents subscribe to the feed, so the details that matter are
 * all-day DTEND exclusivity, RFC 5545 escaping, absolute URLs and per-school
 * UIDs; the data must never cross schools.
 */
const NOW = new Date("2026-10-21T08:00:00Z");

describe("buildICalendar", () => {
  it("renders terms as all-day events with an exclusive end date", () => {
    const ics = buildICalendar({
      schoolId: "school_1",
      calName: "Ykay College",
      origin: "https://ykay.example",
      calendar: {
        session: "2026/2027",
        terms: [
          {
            name: "First Term",
            startsAt: "2026-09-14T00:00:00.000Z",
            endsAt: "2026-12-12T00:00:00.000Z",
          },
        ],
        events: [],
      },
      now: NOW,
    });
    expect(ics).toContain("BEGIN:VCALENDAR");
    expect(ics).toContain("DTSTART;VALUE=DATE:20260914");
    expect(ics).toContain("DTEND;VALUE=DATE:20261213");
    expect(ics).toContain("SUMMARY:First Term (2026/2027)");
    expect(ics).toContain("UID:term-first-term-2026-2027-school_1@eduportal");
    expect(ics.endsWith("END:VCALENDAR\r\n")).toBe(true);
  });

  it("escapes text and uses absolute event links", () => {
    const ics = buildICalendar({
      schoolId: "school_1",
      calName: "Ykay, Lagos",
      origin: "https://ykay.example",
      calendar: {
        session: "2026/2027",
        terms: [],
        events: [
          {
            id: "evt_1",
            title: "Inter-house sports; finals, day 1\nbring kits",
            slug: "inter-house-sports",
            date: "2026-11-05T00:00:00.000Z",
            category: "Event",
            link: "/news-events/inter-house-sports",
          },
        ],
      },
      now: NOW,
    });
    expect(ics).toContain("X-WR-CALNAME:Ykay\\, Lagos");
    expect(ics).toContain("SUMMARY:Inter-house sports\; finals\\, day 1\\nbring kits");
    expect(ics).toContain("DTSTART;VALUE=DATE:20261105");
    expect(ics).toContain("URL:https://ykay.example/news-events/inter-house-sports");
  });

  it("skips undated terms instead of emitting invalid entries", () => {
    const ics = buildICalendar({
      schoolId: "school_1",
      calName: "Ykay",
      origin: null,
      calendar: {
        session: "2026/2027",
        terms: [{ name: "Second Term", startsAt: null, endsAt: null }],
        events: [],
      },
      now: NOW,
    });
    expect(ics).not.toContain("BEGIN:VEVENT");
  });
});

describe("public data is scoped to one school", () => {
  beforeEach(() => vi.clearAllMocks());

  it("calendar reads only that school's session, terms and PUBLIC news", async () => {
    mockPrisma.academicSession.findFirst.mockResolvedValue({ id: "sess_1", label: "2026/2027" });
    mockPrisma.term.findMany.mockResolvedValue([]);
    mockPrisma.newsPost.findMany.mockResolvedValue([]);
    await getPublicCalendar("school_2");
    expect(mockPrisma.academicSession.findFirst.mock.calls[0][0].where).toMatchObject({
      schoolId: "school_2",
    });
    expect(mockPrisma.term.findMany.mock.calls[0][0].where).toMatchObject({
      schoolId: "school_2",
      sessionId: "sess_1",
    });
    expect(mockPrisma.newsPost.findMany.mock.calls[0][0].where).toMatchObject({
      schoolId: "school_2",
      isPublished: true,
      audience: "PUBLIC",
    });
  });

  it("staff directory selects no contact fields", async () => {
    mockPrisma.teacherProfile.findMany.mockResolvedValue([]);
    await getPublicStaff("school_2");
    const args = mockPrisma.teacherProfile.findMany.mock.calls[0][0];
    expect(args.where).toMatchObject({ schoolId: "school_2", isActive: true });
    expect(Object.keys(args.select)).not.toEqual(
      expect.arrayContaining(["phone", "email", "address", "user"]),
    );
  });
});
