import { NextRequest } from "next/server";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { mockPrisma } from "../setup";

/**
 * A resubmission must not land on a submission the teacher graded after the
 * student's page checked it: that used to wipe the score and feedback.
 */

vi.mock("@/lib/assignments", async (importOriginal) => {
  const actual = await importOriginal<typeof import("@/lib/assignments")>();
  return {
    ...actual,
    getLearningStudentContext: vi.fn(async () => ({
      user: { id: "u_student", schoolId: "school_1" },
      profile: { id: "sp_1", currentClass: { id: "class_1" } },
    })),
    recordAssignmentAudit: vi.fn(),
  };
});

const params = { params: Promise.resolve({ id: "asg_1" }) };
function submit() {
  return new NextRequest("http://localhost/api/student/assignments/asg_1/submit", {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({ content: "My essay" }),
  });
}

beforeEach(() => {
  vi.clearAllMocks();
  mockPrisma.assignment.findFirst.mockResolvedValue({
    id: "asg_1",
    status: "PUBLISHED",
    dueAt: new Date(Date.now() + 86_400_000),
  });
});

describe("POST /api/student/assignments/[id]/submit", () => {
  it("resubmits only while the submission is still in the state that was checked", async () => {
    mockPrisma.assignmentSubmission.findUnique.mockResolvedValue({
      id: "sub_1",
      status: "SUBMITTED",
    });
    mockPrisma.assignmentSubmission.updateMany.mockResolvedValue({ count: 1 });
    mockPrisma.assignmentSubmission.findUniqueOrThrow.mockResolvedValue({
      id: "sub_1",
      content: "My essay",
      attachmentUrl: null,
      status: "SUBMITTED",
      submittedAt: new Date(),
    });
    const { POST } = await import("@/app/api/student/assignments/[id]/submit/route");
    const res = await POST(submit(), params);
    expect(res.status).toBe(200);
    expect(mockPrisma.assignmentSubmission.updateMany).toHaveBeenCalledWith(
      expect.objectContaining({
        where: { id: "sub_1", schoolId: "school_1", status: "SUBMITTED" },
      }),
    );
  });

  it("refuses with 409 when the teacher graded it in between, leaving the grade alone", async () => {
    mockPrisma.assignmentSubmission.findUnique.mockResolvedValue({
      id: "sub_1",
      status: "SUBMITTED",
    });
    mockPrisma.assignmentSubmission.updateMany.mockResolvedValue({ count: 0 });
    const { POST } = await import("@/app/api/student/assignments/[id]/submit/route");
    const res = await POST(submit(), params);
    expect(res.status).toBe(409);
    expect(mockPrisma.assignmentSubmission.findUniqueOrThrow).not.toHaveBeenCalled();
  });

  it("turns a double-clicked first submission into 409, not 500", async () => {
    mockPrisma.assignmentSubmission.findUnique.mockResolvedValue(null);
    mockPrisma.assignmentSubmission.create.mockRejectedValue(
      Object.assign(new Error("unique"), { code: "P2002" }),
    );
    const { POST } = await import("@/app/api/student/assignments/[id]/submit/route");
    const res = await POST(submit(), params);
    expect(res.status).toBe(409);
  });
});
