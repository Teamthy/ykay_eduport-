import { beforeEach, describe, expect, it, vi } from "vitest";
import { cbtContributionsForClass } from "@/lib/results";
import { buildSubjectLine } from "@/lib/results-engine";
import { mockPrisma } from "../setup";

/**
 * In EduPortal a CBT score reaches a term result only through the release
 * path (ExamGradebookSync writes it into the gradebook). Compilation must not
 * adopt exam attempts on its own: that would count a released paper twice and
 * leak an unreleased score into a permanent result.
 */
describe("term-result compilation and CBT", () => {
  beforeEach(() => {
    vi.clearAllMocks();
  });

  it("contributes no CBT of its own, even when graded attempts exist", async () => {
    mockPrisma.exam.findMany.mockResolvedValue([
      {
        subjectName: "Biology",
        attempts: [{ id: "a1", studentProfileId: "s1", totalScore: 9, status: "GRADED" }],
      },
    ]);

    const contributions = await cbtContributionsForClass({
      schoolId: "school_1",
      classId: "class_1",
      sessionLabel: "2026/2027",
      termIndex: 1,
    });

    expect(contributions.size).toBe(0);
    expect(mockPrisma.exam.findMany).not.toHaveBeenCalled();
  });

  it("compiles a released CBT score exactly once, from the gradebook", () => {
    // The release sync already wrote the CBT exam score (42/60) into the entry.
    const line = buildSubjectLine({
      subjectName: "Biology",
      subjectId: null,
      gradebook: {
        scores: { ca1: 10, ca2: 8, midterm: 0, assignment: 0, exam: 42 },
        comment: null,
      },
      cbt: null,
    });

    expect(line).not.toBeNull();
    expect(line!.source).toBe("GRADEBOOK");
    expect(line!.scores.exam).toBe(42);
    expect(line!.total).toBe(60);
    expect(line!.cbtAttemptId).toBeNull();
  });
});
