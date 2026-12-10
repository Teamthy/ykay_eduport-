import { beforeEach, describe, expect, it, vi } from "vitest";
import { mockPrisma } from "../setup";

/**
 * Two admins pressing "Release" together.
 *
 * Both requests used to read the same drafts. The status guard on the update
 * let only one of them flip each card, but the other still created every
 * in-app notification, so parents and students were told twice. The release
 * now locks the drafts and notifies only for the cards it actually released.
 */

vi.mock("@/lib/session", () => ({
  requireRole: vi.fn(async () => ({ id: "u_admin", schoolId: "school_1", role: "ADMIN" })),
}));

function draft(id: string) {
  return {
    id,
    reportNumber: `RC/26/T1/${id}`,
    termLabel: "First Term",
    sessionLabel: "2025/2026",
    overallAverage: 70,
    overallGrade: "B",
    studentProfile: {
      displayName: `Student ${id}`,
      guardianName: "Guardian",
      guardianEmail: null,
      userId: `stu_${id}`,
      parentLinks: [{ parentProfile: { userId: `par_${id}`, displayName: "Parent" } }],
    },
  };
}

function request(body: unknown) {
  return {
    json: async () => body,
    headers: new Headers(),
  } as never;
}

describe("POST /api/admin/report-cards/release", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    mockPrisma.reportCard.findMany.mockResolvedValue([draft("a"), draft("b")]);
    mockPrisma.notificationPreference.findUnique.mockResolvedValue(null);
    mockPrisma.userNotification.create.mockResolvedValue({});
    mockPrisma.auditLog.create.mockResolvedValue({});
    mockPrisma.school.findUnique.mockResolvedValue({ name: "St Mary's" });
  });

  it("notifies only for the cards this request actually released", async () => {
    // "b" was released by a concurrent request: it is no longer a draft once
    // the lock is granted.
    mockPrisma.$queryRaw.mockResolvedValue([{ id: "a" }]);
    mockPrisma.reportCard.updateMany.mockResolvedValue({ count: 1 });

    const { POST } = await import("@/app/api/admin/report-cards/release/route");
    const res = await POST(request({}));
    const body = await res.json();

    expect(body.released).toBe(1);
    const updated = mockPrisma.reportCard.updateMany.mock.calls[0][0];
    expect(updated.where.id).toEqual({ in: ["a"] });
    const notified = mockPrisma.userNotification.create.mock.calls.map(
      (call: Array<{ data: { userId: string } }>) => call[0].data.userId,
    );
    expect(notified.sort()).toEqual(["par_a", "stu_a"]);
  });

  it("does nothing when every draft was released by someone else", async () => {
    mockPrisma.$queryRaw.mockResolvedValue([]);

    const { POST } = await import("@/app/api/admin/report-cards/release/route");
    const res = await POST(request({}));
    const body = await res.json();

    expect(body.released).toBe(0);
    expect(mockPrisma.reportCard.updateMany).not.toHaveBeenCalled();
    expect(mockPrisma.userNotification.create).not.toHaveBeenCalled();
  });

  it("names the school that issued the report, not a hard-coded one", async () => {
    mockPrisma.reportCard.findMany.mockResolvedValue([
      {
        ...draft("a"),
        studentProfile: { ...draft("a").studentProfile, guardianEmail: "g@x.test" },
      },
    ]);
    mockPrisma.$queryRaw.mockResolvedValue([{ id: "a" }]);
    mockPrisma.reportCard.updateMany.mockResolvedValue({ count: 1 });
    mockPrisma.notificationJob.upsert.mockResolvedValue({});

    const { POST } = await import("@/app/api/admin/report-cards/release/route");
    await POST(request({}));

    const job = mockPrisma.notificationJob.upsert.mock.calls[0][0];
    expect(job.create.subject).toBe("Report card released — St Mary's");
  });
});
