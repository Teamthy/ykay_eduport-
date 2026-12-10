import { beforeEach, describe, expect, it, vi } from "vitest";
import { mockPrisma } from "../setup";
import { attendanceSessionLockKey } from "@/lib/attendance-write-lock";

/**
 * Deciding an attendance correction request.
 *
 * Approval unlocks a submitted register, so it must (a) take the same lock as
 * the teacher's register writes and (b) happen once: two reviewers acting
 * together used to both succeed, last write winning.
 */

vi.mock("@/lib/session", () => ({
  requireRole: vi.fn(async () => ({ id: "u_admin", schoolId: "school_1", role: "ADMIN" })),
}));

const scope = {
  schoolId: "school_1",
  classId: "class_1",
  sessionDate: new Date("2026-10-13T00:00:00.000Z"),
  periodKey: "DAILY_REGISTER",
};

function patch(body: unknown) {
  return { json: async () => body, headers: new Headers() } as never;
}

describe("PATCH /api/admin/attendance/corrections", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    mockPrisma.attendanceCorrectionRequest.findFirst.mockResolvedValue({
      id: "req_1",
      status: "PENDING",
      attendanceSessionId: "sess_1",
      attendanceSession: scope,
    });
    mockPrisma.attendanceCorrectionRequest.findUniqueOrThrow.mockResolvedValue({
      id: "req_1",
      status: "APPROVED",
      resolutionNote: null,
      attendanceSessionId: "sess_1",
    });
    mockPrisma.attendanceSession.update.mockResolvedValue({});
    mockPrisma.auditLog.create.mockResolvedValue({});
    mockPrisma.$executeRaw.mockResolvedValue(0);
  });

  it("takes the register's write lock before unlocking it", async () => {
    mockPrisma.attendanceCorrectionRequest.updateMany.mockResolvedValue({ count: 1 });

    const { PATCH } = await import("@/app/api/admin/attendance/corrections/route");
    const res = await PATCH(patch({ requestId: "req_1", decision: "APPROVED" }));

    expect(res.status).toBe(200);
    const [, key] = mockPrisma.$executeRaw.mock.calls[0] as [TemplateStringsArray, string];
    expect(key).toBe(attendanceSessionLockKey(scope));
    expect(mockPrisma.attendanceSession.update).toHaveBeenCalledWith({
      where: { id: "sess_1" },
      data: { isLocked: false, submittedAt: null },
    });
  });

  it("decides a request only while it is still pending", async () => {
    mockPrisma.attendanceCorrectionRequest.updateMany.mockResolvedValue({ count: 0 });

    const { PATCH } = await import("@/app/api/admin/attendance/corrections/route");
    const res = await PATCH(patch({ requestId: "req_1", decision: "APPROVED" }));

    expect(res.status).toBe(409);
    expect(mockPrisma.attendanceCorrectionRequest.updateMany.mock.calls[0][0].where).toEqual({
      id: "req_1",
      status: "PENDING",
    });
    // The register is NOT unlocked by a second, losing decision.
    expect(mockPrisma.attendanceSession.update).not.toHaveBeenCalled();
  });
});
