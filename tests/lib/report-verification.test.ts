import { beforeEach, describe, expect, it, vi } from "vitest";
import { headers } from "next/headers";
import { mockPrisma } from "../setup";

/**
 * Public report-card verification.
 *
 * /verify/report/<x> used to look a card up by its report number —
 * RC/{year}/T{term}/{studentId}, built from an id printed on ID cards — with
 * no school filter. Anyone could read any child's name, class, average and
 * position in any school by guessing. It now accepts only the card's opaque
 * verificationCode, and on a school's own domain only that school's cards.
 */

vi.mock("@/components/Header", () => ({ default: () => null }));
vi.mock("@/components/Footer", () => ({ default: () => null }));

const CODE = "rc_0123456789abcdef0123456789abcdef";

function onHost(host: string | null) {
  vi.mocked(headers).mockResolvedValue({
    get: (name: string) => (name.toLowerCase() === "host" ? host : null),
  } as never);
}

async function render(segment: string) {
  const { default: VerifyReportPage } = await import("@/app/verify/report/[reportNumber]/page");
  return VerifyReportPage({ params: Promise.resolve({ reportNumber: segment }) });
}

describe("public report verification", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    mockPrisma.reportCard.findFirst.mockResolvedValue(null);
    // Platform host: no custom domain or subdomain matches.
    mockPrisma.school.findFirst.mockResolvedValue(null);
    onHost("portal.example.test");
  });

  it("never looks a card up by its guessable report number", async () => {
    await render(encodeURIComponent("RC/2026/T1/YKC-0042"));
    expect(mockPrisma.reportCard.findFirst).not.toHaveBeenCalled();
  });

  it("looks a card up only by its verification code, and only once released", async () => {
    await render(CODE);
    const where = mockPrisma.reportCard.findFirst.mock.calls[0][0].where;
    expect(where.verificationCode).toBe(CODE);
    expect(where.status).toBe("RELEASED");
    expect(where).not.toHaveProperty("reportNumber");
  });

  it("on a school's own domain, verifies only that school's cards", async () => {
    onHost("portal.stmarys.edu.ng");
    mockPrisma.school.findFirst.mockImplementation(async (args: unknown) => {
      const where = (args as { where: { customDomain?: string } }).where;
      return where.customDomain === "portal.stmarys.edu.ng"
        ? {
            id: "school_stmarys",
            slug: "stmarys",
            name: "St Mary's",
            subdomain: null,
            customDomain: "portal.stmarys.edu.ng",
            status: "ACTIVE",
          }
        : null;
    });

    await render(CODE);
    const where = mockPrisma.reportCard.findFirst.mock.calls[0][0].where;
    expect(where.schoolId).toBe("school_stmarys");
  });

  it("rejects malformed codes without touching the database", async () => {
    for (const bad of ["rc_", "rc_XYZ", `${CODE}0`, "%E0%A4%A", "' OR 1=1 --"]) {
      await render(bad);
    }
    expect(mockPrisma.reportCard.findFirst).not.toHaveBeenCalled();
  });
});

describe("report card payloads", () => {
  it("withhold the verification code until the card is released", async () => {
    const { mapReportCardCard } = await import("@/lib/report-cards");
    const base = {
      id: "rc1",
      reportNumber: "RC/2026/T1/YKC-0042",
      sessionLabel: "2025/2026",
      termLabel: "First Term",
      overallAverage: 70,
      overallGrade: "B",
      generatedAt: new Date(),
      releasedAt: null,
      verificationCode: CODE,
    };
    expect(mapReportCardCard({ ...base, status: "DRAFT" as never }).verificationCode).toBeNull();
    expect(mapReportCardCard({ ...base, status: "RELEASED" as never }).verificationCode).toBe(CODE);
  });
});
