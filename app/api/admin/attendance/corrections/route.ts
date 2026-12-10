import { AttendanceCorrectionStatus, UserRole } from "@prisma/client";
import { NextRequest, NextResponse } from "next/server";
import { z } from "zod";
import { prisma } from "@/lib/prisma";
import { acquireAttendanceSessionWriteLock } from "@/lib/attendance-write-lock";
import { getClientIp } from "@/lib/requests";
import { requireRole } from "@/lib/session";

class CorrectionAlreadyDecidedError extends Error {}

const allowedRoles = [UserRole.ADMIN, UserRole.DIRECTOR, UserRole.COORDINATOR];
const updateSchema = z.object({
  requestId: z.string().trim().min(1),
  decision: z.enum(["APPROVED", "REJECTED"]),
  resolutionNote: z.string().trim().max(500).optional(),
});

export async function GET() {
  const user = await requireRole(allowedRoles);
  if (!user) return NextResponse.json({ error: "Unauthorized" }, { status: 401 });

  const requests = await prisma.attendanceCorrectionRequest.findMany({
    take: 500,
    where: {
      schoolId: user.schoolId,
    },
    orderBy: [{ status: "asc" }, { createdAt: "desc" }],
    select: {
      id: true,
      reason: true,
      status: true,
      resolutionNote: true,
      createdAt: true,
      reviewedAt: true,
      attendanceSession: {
        select: {
          id: true,
          sessionDate: true,
          periodKey: true,
          isLocked: true,
          classroom: { select: { displayName: true } },
        },
      },
      teacherProfile: {
        select: {
          displayName: true,
        },
      },
      requestedBy: {
        select: {
          name: true,
          email: true,
        },
      },
      reviewedBy: {
        select: {
          name: true,
        },
      },
    },
  });

  return NextResponse.json({ requests });
}

export async function PATCH(request: NextRequest) {
  const user = await requireRole(allowedRoles);
  if (!user) return NextResponse.json({ error: "Unauthorized" }, { status: 401 });

  try {
    const payload = updateSchema.parse(await request.json());
    const existing = await prisma.attendanceCorrectionRequest.findFirst({
      where: {
        id: payload.requestId,
        schoolId: user.schoolId,
      },
      select: {
        id: true,
        status: true,
        attendanceSessionId: true,
        attendanceSession: {
          select: { schoolId: true, classId: true, sessionDate: true, periodKey: true },
        },
      },
    });

    if (!existing) {
      return NextResponse.json({ error: "Correction request not found." }, { status: 404 });
    }

    const decision = payload.decision as AttendanceCorrectionStatus;
    const ipAddress = getClientIp(request);

    const updated = await prisma.$transaction(async (tx) => {
      // Same lock as the teacher's register writes, so an approval cannot
      // interleave with a save that read the register's lock state earlier.
      await acquireAttendanceSessionWriteLock(tx, existing.attendanceSession);

      // Decide each request once. Two reviewers acting together (one
      // approving, one rejecting) used to both succeed, last write winning,
      // with an unlock already applied by the approval.
      const decided = await tx.attendanceCorrectionRequest.updateMany({
        where: { id: existing.id, status: AttendanceCorrectionStatus.PENDING },
        data: {
          status: decision,
          resolutionNote: payload.resolutionNote || null,
          reviewedAt: new Date(),
          reviewedByUserId: user.id,
        },
      });
      if (decided.count === 0) throw new CorrectionAlreadyDecidedError();
      const correctionRequest = await tx.attendanceCorrectionRequest.findUniqueOrThrow({
        where: { id: existing.id },
        select: {
          id: true,
          status: true,
          resolutionNote: true,
          attendanceSessionId: true,
        },
      });

      if (decision === AttendanceCorrectionStatus.APPROVED) {
        await tx.attendanceSession.update({
          where: { id: existing.attendanceSessionId },
          data: {
            isLocked: false,
            submittedAt: null,
          },
        });
      }

      await tx.auditLog.create({
        data: {
          schoolId: user.schoolId,
          actorUserId: user.id,
          action:
            decision === AttendanceCorrectionStatus.APPROVED
              ? "ATTENDANCE_CORRECTION_APPROVED"
              : "ATTENDANCE_CORRECTION_REJECTED",
          entityType: "AttendanceCorrectionRequest",
          entityId: correctionRequest.id,
          ipAddress,
          metadata: {
            attendanceSessionId: correctionRequest.attendanceSessionId,
            resolutionNote: payload.resolutionNote || null,
          },
        },
      });

      return correctionRequest;
    });

    return NextResponse.json({ request: updated });
  } catch (error) {
    if (error instanceof CorrectionAlreadyDecidedError) {
      return NextResponse.json(
        { error: "This correction request has already been decided." },
        { status: 409 },
      );
    }
    return NextResponse.json({ error: "Unable to update correction request." }, { status: 400 });
  }
}
