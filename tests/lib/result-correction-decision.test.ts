import { beforeEach, describe, expect, it } from "vitest";
import { mockPrisma } from "../setup";
import { decideResultCorrection } from "@/lib/result-corrections";

/**
 * Deciding a post-lock result correction must happen exactly once, and two
 * approved corrections on one entry must not compute totals from stale reads.
 */

const pending = {
  id: "rc_1",
  schoolId: "school_1",
  entryId: "entry_1",
  gradebookId: "gb_1",
  field: "exam",
  oldValue: "40",
  newValue: "52",
  status: "PENDING",
  requestedByUserId: "u_teacher",
};
const approver = { userId: "u_admin", role: "ADMIN" };

beforeEach(() => {
  mockPrisma.resultCorrectionRequest.findFirst.mockReset().mockResolvedValue(pending);
  mockPrisma.resultCorrectionRequest.updateMany.mockReset();
  mockPrisma.resultCorrectionRequest.update.mockReset().mockResolvedValue({
    ...pending,
    status: "APPLIED",
  });
  mockPrisma.resultCorrectionRequest.findUniqueOrThrow.mockReset();
  mockPrisma.$queryRaw.mockReset().mockResolvedValue([]);
  mockPrisma.gradebookEntry.findFirst.mockReset().mockResolvedValue({
    id: "entry_1",
    studentProfileId: "sp_1",
    ca1: 10,
    ca2: 10,
    midterm: 10,
    assignment: 5,
    exam: 40,
    total: 75,
    grade: "A",
    comment: null,
    gradebook: {
      schoolId: "school_1",
      status: "LOCKED",
      sessionLabel: "2026/2027",
      termLabel: "First Term",
      subjectName: "Maths",
    },
  });
  mockPrisma.gradebookEntry.update.mockReset().mockResolvedValue({});
  mockPrisma.reportCard.count.mockReset().mockResolvedValue(0);
  mockPrisma.auditLog.create.mockReset().mockResolvedValue({});
});

describe("decideResultCorrection", () => {
  it("claims the PENDING request and locks the entry before applying", async () => {
    mockPrisma.resultCorrectionRequest.updateMany.mockResolvedValue({ count: 1 });
    await decideResultCorrection({
      schoolId: "school_1",
      correctionId: "rc_1",
      approve: true,
      actor: approver,
    });
    expect(mockPrisma.resultCorrectionRequest.updateMany).toHaveBeenCalledWith(
      expect.objectContaining({
        where: { id: "rc_1", schoolId: "school_1", status: "PENDING" },
      }),
    );
    const sql = (mockPrisma.$queryRaw.mock.calls[0][0] as TemplateStringsArray).join("?");
    expect(sql).toContain('FROM "GradebookEntry"');
    expect(sql).toContain("FOR UPDATE");
    expect(mockPrisma.gradebookEntry.update).toHaveBeenCalledTimes(1);
  });

  it("does not apply when another reviewer decided it first", async () => {
    mockPrisma.resultCorrectionRequest.updateMany.mockResolvedValue({ count: 0 });
    await expect(
      decideResultCorrection({
        schoolId: "school_1",
        correctionId: "rc_1",
        approve: true,
        actor: approver,
      }),
    ).rejects.toThrow(/already been decided/);
    expect(mockPrisma.gradebookEntry.update).not.toHaveBeenCalled();
  });

  it("a rejection racing an approval cannot overwrite it", async () => {
    mockPrisma.resultCorrectionRequest.updateMany.mockResolvedValue({ count: 0 });
    await expect(
      decideResultCorrection({
        schoolId: "school_1",
        correctionId: "rc_1",
        approve: false,
        actor: approver,
      }),
    ).rejects.toThrow(/already been decided/);
    expect(mockPrisma.resultCorrectionRequest.update).not.toHaveBeenCalled();
  });

  it("keeps maker-checker: the requester cannot decide", async () => {
    await expect(
      decideResultCorrection({
        schoolId: "school_1",
        correctionId: "rc_1",
        approve: true,
        actor: { userId: "u_teacher", role: "ADMIN" },
      }),
    ).rejects.toThrow(/cannot decide/);
  });
});
