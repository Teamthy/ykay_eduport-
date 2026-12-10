import { AssignmentSubmissionStatus } from "@prisma/client";
import { NextRequest } from "next/server";
import { z } from "zod";
import {
  canStudentSubmitAssignment,
  getLearningStudentContext,
  MAX_ASSIGNMENT_CONTENT_LENGTH,
  normalizeHttpsUrl,
  recordAssignmentAudit,
} from "@/lib/assignments";
import { prisma } from "@/lib/prisma";
import { jsonNoStore } from "@/lib/requests";

export const runtime = "nodejs";
export const dynamic = "force-dynamic";

const submitSchema = z.object({
  content: z.string().trim().min(1).max(MAX_ASSIGNMENT_CONTENT_LENGTH),
  attachmentUrl: z.string().trim().max(2048).optional().nullable(),
});

export async function POST(request: NextRequest, { params }: { params: Promise<{ id: string }> }) {
  const { id } = await params;
  const context = await getLearningStudentContext();
  if (!context) {
    return jsonNoStore(
      { error: "No live student profile is linked to this account yet." },
      { status: 404 },
    );
  }

  let input: z.infer<typeof submitSchema>;
  try {
    input = submitSchema.parse(await request.json());
  } catch (error) {
    const message =
      error instanceof z.ZodError ? error.issues[0]?.message : "Could not read the submission.";
    return jsonNoStore({ error: message ?? "Could not read the submission." }, { status: 422 });
  }

  const attachmentUrl = input.attachmentUrl?.trim() ? normalizeHttpsUrl(input.attachmentUrl) : null;
  if (input.attachmentUrl?.trim() && !attachmentUrl) {
    return jsonNoStore(
      { error: "Attachment link must be a valid HTTPS link without embedded credentials." },
      { status: 422 },
    );
  }

  const assignment = await prisma.assignment.findFirst({
    where: {
      id,
      schoolId: context.user.schoolId,
      classId: context.profile.currentClass.id,
    },
  });
  if (!assignment) return jsonNoStore({ error: "Assignment not found." }, { status: 404 });

  const existing = await prisma.assignmentSubmission.findUnique({
    where: {
      assignmentId_studentProfileId: {
        assignmentId: assignment.id,
        studentProfileId: context.profile.id,
      },
    },
  });

  const now = new Date();
  const decision = canStudentSubmitAssignment({
    assignmentStatus: assignment.status,
    dueAt: assignment.dueAt,
    existingStatus: existing?.status ?? null,
    now,
  });
  if (!decision.allowed) {
    return jsonNoStore({ error: decision.reason }, { status: 409 });
  }

  // The decision above was made against `existing.status`. Write only if the
  // row is still in that state: a plain upsert here let a resubmission land
  // just after the teacher graded it and silently wipe the score and feedback.
  const conflict = () =>
    jsonNoStore(
      { error: "This submission changed while you were sending it. Reload and try again." },
      { status: 409 },
    );
  const fields = {
    content: input.content,
    attachmentUrl,
    status: AssignmentSubmissionStatus.SUBMITTED,
    submittedAt: now,
  };
  let submission;
  if (existing) {
    const claimed = await prisma.assignmentSubmission.updateMany({
      where: { id: existing.id, schoolId: context.user.schoolId, status: existing.status },
      data: { ...fields, score: null, feedback: null, gradedAt: null, gradedByUserId: null },
    });
    if (claimed.count !== 1) return conflict();
    submission = await prisma.assignmentSubmission.findUniqueOrThrow({
      where: { id: existing.id },
    });
  } else {
    try {
      submission = await prisma.assignmentSubmission.create({
        data: {
          ...fields,
          schoolId: context.user.schoolId,
          assignmentId: assignment.id,
          studentProfileId: context.profile.id,
        },
      });
    } catch (error) {
      // A double-click raced us to the first submission.
      if ((error as { code?: unknown })?.code === "P2002") return conflict();
      throw error;
    }
  }

  await recordAssignmentAudit({
    request,
    schoolId: context.user.schoolId,
    actorUserId: context.user.id,
    action: existing ? "ASSIGNMENT_RESUBMITTED" : "ASSIGNMENT_SUBMITTED",
    entityType: "AssignmentSubmission",
    entityId: submission.id,
    metadata: {
      assignmentId: assignment.id,
      studentProfileId: context.profile.id,
      isLate: decision.isLate,
    },
  });

  return jsonNoStore({
    ok: true,
    isLate: decision.isLate,
    submission: {
      id: submission.id,
      content: submission.content,
      attachmentUrl: submission.attachmentUrl,
      status: submission.status,
      submittedAt: submission.submittedAt.toISOString(),
    },
  });
}
