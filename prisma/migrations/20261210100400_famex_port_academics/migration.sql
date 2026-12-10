-- Famex port (Batch 0), 5/9: results and student records - school stages and
-- grade bands, compiled term results, promotion decisions, result correction
-- requests, student lifecycle / alumni, activation and guardian-verification
-- tokens.
--
-- Tenant rules: every table has schoolId (including "TermResultSubject", which
-- had none in Famex) and the standard RLS policies. Uniques are per school or
-- on an id that is itself school-bound. Edges to academic history
-- (StudentProfile, SchoolClass, AcademicSession, Term, SubjectGradebook,
-- GradebookEntry) are ON DELETE RESTRICT; only pure composition
-- (TermResult -> TermResultSubject) cascades.
--
-- "TermResult" / "ClassTermResult" carry optional sessionId / termId next to
-- Famex's (sessionLabel, termIndex) key so compiled results join to
-- "Exam"."termId" and "FeeInvoice"."termId".
--
-- Online safety:
--   - ADD COLUMN on "SchoolClass" / "StudentProfile": constant defaults or
--     nullable, catalog-only.
--   - Three UPDATEs backfill "SchoolClass"."stage" (row locks, a few hundred
--     rows) and two backfill "StudentProfile" lifecycle (row locks on graduated
--     or inactive students only). No row is deleted; isActive is not changed.
--   - CREATE INDEX on "SchoolClass" and CREATE [UNIQUE] INDEX on
--     "StudentProfile" are non-concurrent and block writes to those tables
--     while they build (seconds at most on tens of thousands of students).
--     The alumni unique index cannot fail: alumniNumber embeds studentId, which
--     is unique per school.
--
-- Forward-only. Rollback: drop the nine new tables, the added columns and the
-- ten enums. The backfilled values live only in the added columns.

-- Enums
CREATE TYPE "StudentActivationChannel" AS ENUM ('EMAIL', 'SMS');

CREATE TYPE "StudentActivationDeliveryStatus" AS ENUM ('PENDING', 'ACCEPTED', 'FAILED');

CREATE TYPE "ResultCorrectionStatus" AS ENUM ('PENDING', 'APPLIED', 'REJECTED');

CREATE TYPE "SchoolStage" AS ENUM ('EARLY_YEARS', 'PRIMARY', 'JUNIOR_SECONDARY', 'SENIOR_SECONDARY');

CREATE TYPE "GradingMode" AS ENUM ('PERCENTAGE', 'DESCRIPTOR');

CREATE TYPE "ResultSource" AS ENUM ('GRADEBOOK', 'CBT', 'MANUAL');

CREATE TYPE "ClassResultStatus" AS ENUM ('DRAFT', 'COMPILED', 'RELEASED');

CREATE TYPE "ResultLineStatus" AS ENUM ('INCLUDED', 'EXCLUDED');

CREATE TYPE "PromotionStatus" AS ENUM ('PENDING', 'PROMOTED', 'REPEATED', 'GRADUATED', 'WITHDRAWN', 'TRANSFERRED');

CREATE TYPE "StudentLifecycleStatus" AS ENUM ('APPLICANT', 'ACTIVE', 'GRADUATED', 'WITHDRAWN', 'TRANSFERRED', 'EXPELLED', 'ARCHIVED');

-- Existing tables: additive columns (constant defaults only, so no table rewrite)
ALTER TABLE "SchoolClass" ADD COLUMN     "stage" "SchoolStage" NOT NULL DEFAULT 'JUNIOR_SECONDARY';

ALTER TABLE "StudentProfile" ADD COLUMN     "alumniNumber" TEXT,
ADD COLUMN     "dataRetentionUntil" TIMESTAMP(3),
ADD COLUMN     "deactivatedAt" TIMESTAMP(3),
ADD COLUMN     "graduatedAt" TIMESTAMP(3),
ADD COLUMN     "lifecycleStatus" "StudentLifecycleStatus" NOT NULL DEFAULT 'ACTIVE';

-- Backfill: class stage from the level string. Anything unrecognised keeps the
-- JUNIOR_SECONDARY default, which is how the product behaved before stages.
UPDATE "SchoolClass" SET "stage" = 'EARLY_YEARS'      WHERE upper("level") IN ('CRE', 'NUR1', 'NUR2', 'KG', 'KG1', 'KG2');
UPDATE "SchoolClass" SET "stage" = 'PRIMARY'          WHERE upper("level") ~ '^PRI[1-6]$';
UPDATE "SchoolClass" SET "stage" = 'SENIOR_SECONDARY' WHERE upper("level") ~ '^SS[1-3]$';

-- Backfill: lifecycle from enrolment history. A student with a GRADUATED
-- enrolment becomes GRADUATED with a per-school alumni number
-- "<graduation year>-<studentId>" (studentId is already unique per school) and
-- a 10-year retention date. Nothing is deleted or deactivated here.
UPDATE "StudentProfile" sp
SET "lifecycleStatus" = 'GRADUATED',
    "graduatedAt" = g."graduatedAt",
    "alumniNumber" = COALESCE(sp."alumniNumber",
      EXTRACT(YEAR FROM COALESCE(g."graduatedAt", CURRENT_TIMESTAMP))::int::text || '-' || sp."studentId"),
    "dataRetentionUntil" = COALESCE(g."graduatedAt", CURRENT_TIMESTAMP) + INTERVAL '10 years'
FROM (
  SELECT e."studentProfileId", MAX(e."completedAt") AS "graduatedAt"
  FROM "StudentEnrolment" e
  WHERE e."outcome" = 'GRADUATED'
  GROUP BY e."studentProfileId"
) g
WHERE g."studentProfileId" = sp."id";

-- An inactive profile with no graduation on record is ARCHIVED: history kept,
-- login already disabled by isActive = false.
UPDATE "StudentProfile"
SET "lifecycleStatus" = 'ARCHIVED', "deactivatedAt" = CURRENT_TIMESTAMP
WHERE "isActive" = false AND "lifecycleStatus" = 'ACTIVE';

-- New tables
CREATE TABLE "TermResult" (
    "id" TEXT NOT NULL,
    "schoolId" TEXT NOT NULL,
    "studentProfileId" TEXT NOT NULL,
    "classId" TEXT NOT NULL,
    "sessionId" TEXT,
    "termId" TEXT,
    "sessionLabel" TEXT NOT NULL,
    "termIndex" INTEGER NOT NULL,
    "termLabel" TEXT NOT NULL,
    "status" "ResultLineStatus" NOT NULL DEFAULT 'INCLUDED',
    "totalScore" INTEGER NOT NULL DEFAULT 0,
    "subjectCount" INTEGER NOT NULL DEFAULT 0,
    "average" INTEGER NOT NULL DEFAULT 0,
    "grade" TEXT NOT NULL DEFAULT 'F9',
    "position" TEXT,
    "positionNumber" INTEGER,
    "cumulativeAverage" INTEGER NOT NULL DEFAULT 0,
    "cumulativeGrade" TEXT NOT NULL DEFAULT 'F9',
    "termsCounted" INTEGER NOT NULL DEFAULT 0,
    "compiledAt" TIMESTAMP(3),
    "compiledByUserId" TEXT,
    "classTeacherRemark" TEXT,
    "classTeacherRemarkByUserId" TEXT,
    "classTeacherRemarkAt" TIMESTAMP(3),
    "directorRemark" TEXT,
    "nextResumption" TEXT,
    "attendancePresent" INTEGER NOT NULL DEFAULT 0,
    "attendanceTotal" INTEGER NOT NULL DEFAULT 0,
    "feeBalance" INTEGER NOT NULL DEFAULT 0,
    "classNameSnapshot" TEXT NOT NULL,
    "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
    "updatedAt" TIMESTAMP(3) NOT NULL,

    CONSTRAINT "TermResult_pkey" PRIMARY KEY ("id")
);

CREATE TABLE "TermResultSubject" (
    "id" TEXT NOT NULL,
    "schoolId" TEXT NOT NULL,
    "termResultId" TEXT NOT NULL,
    "subjectName" TEXT NOT NULL,
    "subjectId" TEXT,
    "source" "ResultSource" NOT NULL DEFAULT 'GRADEBOOK',
    "status" "ResultLineStatus" NOT NULL DEFAULT 'INCLUDED',
    "ca1" INTEGER NOT NULL DEFAULT 0,
    "ca2" INTEGER NOT NULL DEFAULT 0,
    "midterm" INTEGER NOT NULL DEFAULT 0,
    "assignment" INTEGER NOT NULL DEFAULT 0,
    "exam" INTEGER NOT NULL DEFAULT 0,
    "total" INTEGER NOT NULL DEFAULT 0,
    "grade" TEXT NOT NULL DEFAULT 'F9',
    "cbtAttempts" INTEGER NOT NULL DEFAULT 0,
    "cbtScore" INTEGER NOT NULL DEFAULT 0,
    "cbtMaxMarks" INTEGER NOT NULL DEFAULT 0,
    "cbtAttemptId" TEXT,
    "comment" TEXT,
    "positionNumber" INTEGER,
    "classAverage" INTEGER NOT NULL DEFAULT 0,
    "sortOrder" INTEGER NOT NULL DEFAULT 0,
    "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
    "updatedAt" TIMESTAMP(3) NOT NULL,

    CONSTRAINT "TermResultSubject_pkey" PRIMARY KEY ("id")
);

CREATE TABLE "ClassTermResult" (
    "id" TEXT NOT NULL,
    "schoolId" TEXT NOT NULL,
    "classId" TEXT NOT NULL,
    "sessionId" TEXT,
    "termId" TEXT,
    "sessionLabel" TEXT NOT NULL,
    "termIndex" INTEGER NOT NULL,
    "termLabel" TEXT NOT NULL,
    "status" "ClassResultStatus" NOT NULL DEFAULT 'DRAFT',
    "compiledAt" TIMESTAMP(3),
    "compiledByUserId" TEXT,
    "releasedAt" TIMESTAMP(3),
    "releasedByUserId" TEXT,
    "studentCount" INTEGER NOT NULL DEFAULT 0,
    "classAverage" INTEGER NOT NULL DEFAULT 0,
    "highestAverage" INTEGER NOT NULL DEFAULT 0,
    "lowestAverage" INTEGER NOT NULL DEFAULT 0,
    "notes" TEXT,
    "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
    "updatedAt" TIMESTAMP(3) NOT NULL,

    CONSTRAINT "ClassTermResult_pkey" PRIMARY KEY ("id")
);

CREATE TABLE "PromotionRecord" (
    "id" TEXT NOT NULL,
    "schoolId" TEXT NOT NULL,
    "studentProfileId" TEXT NOT NULL,
    "fromSessionId" TEXT NOT NULL,
    "fromSessionLabel" TEXT NOT NULL,
    "toSessionId" TEXT,
    "toSessionLabel" TEXT,
    "fromClassId" TEXT NOT NULL,
    "fromClassName" TEXT NOT NULL,
    "toClassId" TEXT,
    "toClassName" TEXT,
    "status" "PromotionStatus" NOT NULL DEFAULT 'PENDING',
    "yearAverage" INTEGER,
    "yearGrade" TEXT,
    "isOverride" BOOLEAN NOT NULL DEFAULT false,
    "proposedStatus" "PromotionStatus",
    "overrideReason" TEXT,
    "decidedByUserId" TEXT,
    "decidedAt" TIMESTAMP(3),
    "blocker" TEXT,
    "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
    "updatedAt" TIMESTAMP(3) NOT NULL,

    CONSTRAINT "PromotionRecord_pkey" PRIMARY KEY ("id")
);

CREATE TABLE "StudentActivationToken" (
    "id" TEXT NOT NULL,
    "schoolId" TEXT NOT NULL,
    "studentProfileId" TEXT NOT NULL,
    "userId" TEXT NOT NULL,
    "tokenHash" TEXT NOT NULL,
    "channel" "StudentActivationChannel" NOT NULL,
    "deliveryStatus" "StudentActivationDeliveryStatus" NOT NULL DEFAULT 'PENDING',
    "expiresAt" TIMESTAMP(3) NOT NULL,
    "acceptedAt" TIMESTAMP(3),
    "usedAt" TIMESTAMP(3),
    "revokedAt" TIMESTAMP(3),
    "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
    "updatedAt" TIMESTAMP(3) NOT NULL,

    CONSTRAINT "StudentActivationToken_pkey" PRIMARY KEY ("id")
);

CREATE TABLE "GuardianContactVerificationToken" (
    "id" TEXT NOT NULL,
    "schoolId" TEXT NOT NULL,
    "studentProfileId" TEXT NOT NULL,
    "userId" TEXT NOT NULL,
    "contactHash" TEXT NOT NULL,
    "tokenHash" TEXT NOT NULL,
    "channel" "StudentActivationChannel" NOT NULL,
    "deliveryStatus" "StudentActivationDeliveryStatus" NOT NULL DEFAULT 'PENDING',
    "expiresAt" TIMESTAMP(3) NOT NULL,
    "acceptedAt" TIMESTAMP(3),
    "verifiedAt" TIMESTAMP(3),
    "usedAt" TIMESTAMP(3),
    "revokedAt" TIMESTAMP(3),
    "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
    "updatedAt" TIMESTAMP(3) NOT NULL,

    CONSTRAINT "GuardianContactVerificationToken_pkey" PRIMARY KEY ("id")
);

CREATE TABLE "StageConfig" (
    "id" TEXT NOT NULL,
    "schoolId" TEXT NOT NULL,
    "stage" "SchoolStage" NOT NULL,
    "isOffered" BOOLEAN NOT NULL DEFAULT true,
    "gradingMode" "GradingMode" NOT NULL DEFAULT 'PERCENTAGE',
    "maxScore" INTEGER NOT NULL DEFAULT 100,
    "passMark" INTEGER NOT NULL DEFAULT 40,
    "usesPositions" BOOLEAN NOT NULL DEFAULT true,
    "usesCbt" BOOLEAN NOT NULL DEFAULT false,
    "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
    "updatedAt" TIMESTAMP(3) NOT NULL,

    CONSTRAINT "StageConfig_pkey" PRIMARY KEY ("id")
);

CREATE TABLE "GradeBand" (
    "id" TEXT NOT NULL,
    "schoolId" TEXT NOT NULL,
    "stage" "SchoolStage" NOT NULL,
    "grade" TEXT NOT NULL,
    "minScore" INTEGER NOT NULL,
    "maxScore" INTEGER NOT NULL,
    "remark" TEXT NOT NULL,
    "points" INTEGER,
    "order" INTEGER NOT NULL,
    "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
    "updatedAt" TIMESTAMP(3) NOT NULL,

    CONSTRAINT "GradeBand_pkey" PRIMARY KEY ("id")
);

CREATE TABLE "ResultCorrectionRequest" (
    "id" TEXT NOT NULL,
    "schoolId" TEXT NOT NULL,
    "gradebookId" TEXT NOT NULL,
    "entryId" TEXT NOT NULL,
    "studentProfileId" TEXT NOT NULL,
    "field" TEXT NOT NULL,
    "oldValue" TEXT NOT NULL,
    "newValue" TEXT NOT NULL,
    "reason" TEXT NOT NULL,
    "status" "ResultCorrectionStatus" NOT NULL DEFAULT 'PENDING',
    "requestedByUserId" TEXT NOT NULL,
    "decidedByUserId" TEXT,
    "decidedAt" TIMESTAMP(3),
    "decisionNote" TEXT,
    "appliedTotal" INTEGER,
    "appliedGrade" TEXT,
    "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
    "updatedAt" TIMESTAMP(3) NOT NULL,

    CONSTRAINT "ResultCorrectionRequest_pkey" PRIMARY KEY ("id")
);

-- Indexes
CREATE INDEX "TermResult_schoolId_sessionLabel_termIndex_classId_idx" ON "TermResult"("schoolId", "sessionLabel", "termIndex", "classId");

CREATE INDEX "TermResult_classId_sessionLabel_termIndex_positionNumber_idx" ON "TermResult"("classId", "sessionLabel", "termIndex", "positionNumber");

CREATE INDEX "TermResult_termId_idx" ON "TermResult"("termId");

CREATE INDEX "TermResult_sessionId_idx" ON "TermResult"("sessionId");

CREATE UNIQUE INDEX "TermResult_studentProfileId_sessionLabel_termIndex_key" ON "TermResult"("studentProfileId", "sessionLabel", "termIndex");

CREATE INDEX "TermResultSubject_termResultId_sortOrder_idx" ON "TermResultSubject"("termResultId", "sortOrder");

CREATE INDEX "TermResultSubject_schoolId_idx" ON "TermResultSubject"("schoolId");

CREATE UNIQUE INDEX "TermResultSubject_termResultId_subjectName_key" ON "TermResultSubject"("termResultId", "subjectName");

CREATE INDEX "ClassTermResult_schoolId_sessionLabel_termIndex_status_idx" ON "ClassTermResult"("schoolId", "sessionLabel", "termIndex", "status");

CREATE INDEX "ClassTermResult_termId_idx" ON "ClassTermResult"("termId");

CREATE INDEX "ClassTermResult_sessionId_idx" ON "ClassTermResult"("sessionId");

CREATE UNIQUE INDEX "ClassTermResult_classId_sessionLabel_termIndex_key" ON "ClassTermResult"("classId", "sessionLabel", "termIndex");

CREATE INDEX "PromotionRecord_schoolId_fromSessionId_status_idx" ON "PromotionRecord"("schoolId", "fromSessionId", "status");

CREATE INDEX "PromotionRecord_toSessionId_idx" ON "PromotionRecord"("toSessionId");

CREATE UNIQUE INDEX "PromotionRecord_studentProfileId_fromSessionId_key" ON "PromotionRecord"("studentProfileId", "fromSessionId");

CREATE UNIQUE INDEX "StudentActivationToken_tokenHash_key" ON "StudentActivationToken"("tokenHash");

CREATE INDEX "StudentActivationToken_schoolId_userId_expiresAt_idx" ON "StudentActivationToken"("schoolId", "userId", "expiresAt");

CREATE INDEX "StudentActivationToken_studentProfileId_createdAt_idx" ON "StudentActivationToken"("studentProfileId", "createdAt");

CREATE UNIQUE INDEX "GuardianContactVerificationToken_tokenHash_key" ON "GuardianContactVerificationToken"("tokenHash");

CREATE INDEX "GuardianContactVerificationToken_schoolId_userId_expiresAt_idx" ON "GuardianContactVerificationToken"("schoolId", "userId", "expiresAt");

CREATE INDEX "GuardianContactVerificationToken_studentProfileId_channel_conta" ON "GuardianContactVerificationToken"("studentProfileId", "channel", "contactHash", "verifiedAt");

CREATE INDEX "StageConfig_schoolId_isOffered_idx" ON "StageConfig"("schoolId", "isOffered");

CREATE UNIQUE INDEX "StageConfig_schoolId_stage_key" ON "StageConfig"("schoolId", "stage");

CREATE INDEX "GradeBand_schoolId_stage_order_idx" ON "GradeBand"("schoolId", "stage", "order");

CREATE UNIQUE INDEX "GradeBand_schoolId_stage_grade_key" ON "GradeBand"("schoolId", "stage", "grade");

CREATE INDEX "ResultCorrectionRequest_schoolId_status_createdAt_idx" ON "ResultCorrectionRequest"("schoolId", "status", "createdAt");

CREATE INDEX "ResultCorrectionRequest_entryId_status_idx" ON "ResultCorrectionRequest"("entryId", "status");

CREATE INDEX "ResultCorrectionRequest_gradebookId_idx" ON "ResultCorrectionRequest"("gradebookId");

CREATE INDEX "SchoolClass_schoolId_stage_idx" ON "SchoolClass"("schoolId", "stage");

CREATE INDEX "StudentProfile_schoolId_lifecycleStatus_idx" ON "StudentProfile"("schoolId", "lifecycleStatus");

CREATE UNIQUE INDEX "StudentProfile_schoolId_alumniNumber_key" ON "StudentProfile"("schoolId", "alumniNumber");

-- Foreign keys
ALTER TABLE "TermResult" ADD CONSTRAINT "TermResult_schoolId_fkey" FOREIGN KEY ("schoolId") REFERENCES "School"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "TermResult" ADD CONSTRAINT "TermResult_studentProfileId_fkey" FOREIGN KEY ("studentProfileId") REFERENCES "StudentProfile"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "TermResult" ADD CONSTRAINT "TermResult_classId_fkey" FOREIGN KEY ("classId") REFERENCES "SchoolClass"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "TermResult" ADD CONSTRAINT "TermResult_sessionId_fkey" FOREIGN KEY ("sessionId") REFERENCES "AcademicSession"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "TermResult" ADD CONSTRAINT "TermResult_termId_fkey" FOREIGN KEY ("termId") REFERENCES "Term"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "TermResultSubject" ADD CONSTRAINT "TermResultSubject_termResultId_fkey" FOREIGN KEY ("termResultId") REFERENCES "TermResult"("id") ON DELETE CASCADE ON UPDATE CASCADE;

ALTER TABLE "TermResultSubject" ADD CONSTRAINT "TermResultSubject_schoolId_fkey" FOREIGN KEY ("schoolId") REFERENCES "School"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "ClassTermResult" ADD CONSTRAINT "ClassTermResult_schoolId_fkey" FOREIGN KEY ("schoolId") REFERENCES "School"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "ClassTermResult" ADD CONSTRAINT "ClassTermResult_classId_fkey" FOREIGN KEY ("classId") REFERENCES "SchoolClass"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "ClassTermResult" ADD CONSTRAINT "ClassTermResult_sessionId_fkey" FOREIGN KEY ("sessionId") REFERENCES "AcademicSession"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "ClassTermResult" ADD CONSTRAINT "ClassTermResult_termId_fkey" FOREIGN KEY ("termId") REFERENCES "Term"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "PromotionRecord" ADD CONSTRAINT "PromotionRecord_schoolId_fkey" FOREIGN KEY ("schoolId") REFERENCES "School"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "PromotionRecord" ADD CONSTRAINT "PromotionRecord_studentProfileId_fkey" FOREIGN KEY ("studentProfileId") REFERENCES "StudentProfile"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "PromotionRecord" ADD CONSTRAINT "PromotionRecord_fromSessionId_fkey" FOREIGN KEY ("fromSessionId") REFERENCES "AcademicSession"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "PromotionRecord" ADD CONSTRAINT "PromotionRecord_toSessionId_fkey" FOREIGN KEY ("toSessionId") REFERENCES "AcademicSession"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "StudentActivationToken" ADD CONSTRAINT "StudentActivationToken_schoolId_fkey" FOREIGN KEY ("schoolId") REFERENCES "School"("id") ON DELETE CASCADE ON UPDATE CASCADE;

ALTER TABLE "StudentActivationToken" ADD CONSTRAINT "StudentActivationToken_studentProfileId_fkey" FOREIGN KEY ("studentProfileId") REFERENCES "StudentProfile"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "StudentActivationToken" ADD CONSTRAINT "StudentActivationToken_userId_fkey" FOREIGN KEY ("userId") REFERENCES "User"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "GuardianContactVerificationToken" ADD CONSTRAINT "GuardianContactVerificationToken_schoolId_fkey" FOREIGN KEY ("schoolId") REFERENCES "School"("id") ON DELETE CASCADE ON UPDATE CASCADE;

ALTER TABLE "GuardianContactVerificationToken" ADD CONSTRAINT "GuardianContactVerificationToken_studentProfileId_fkey" FOREIGN KEY ("studentProfileId") REFERENCES "StudentProfile"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "GuardianContactVerificationToken" ADD CONSTRAINT "GuardianContactVerificationToken_userId_fkey" FOREIGN KEY ("userId") REFERENCES "User"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "StageConfig" ADD CONSTRAINT "StageConfig_schoolId_fkey" FOREIGN KEY ("schoolId") REFERENCES "School"("id") ON DELETE CASCADE ON UPDATE CASCADE;

ALTER TABLE "GradeBand" ADD CONSTRAINT "GradeBand_schoolId_fkey" FOREIGN KEY ("schoolId") REFERENCES "School"("id") ON DELETE CASCADE ON UPDATE CASCADE;

ALTER TABLE "ResultCorrectionRequest" ADD CONSTRAINT "ResultCorrectionRequest_schoolId_fkey" FOREIGN KEY ("schoolId") REFERENCES "School"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "ResultCorrectionRequest" ADD CONSTRAINT "ResultCorrectionRequest_gradebookId_fkey" FOREIGN KEY ("gradebookId") REFERENCES "SubjectGradebook"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "ResultCorrectionRequest" ADD CONSTRAINT "ResultCorrectionRequest_entryId_fkey" FOREIGN KEY ("entryId") REFERENCES "GradebookEntry"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "ResultCorrectionRequest" ADD CONSTRAINT "ResultCorrectionRequest_studentProfileId_fkey" FOREIGN KEY ("studentProfileId") REFERENCES "StudentProfile"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

-- Tenant isolation: every new schoolId table gets the standard policies.
SELECT eduos_apply_tenant_rls('TermResult');
SELECT eduos_apply_tenant_rls('TermResultSubject');
SELECT eduos_apply_tenant_rls('ClassTermResult');
SELECT eduos_apply_tenant_rls('PromotionRecord');
SELECT eduos_apply_tenant_rls('StudentActivationToken');
SELECT eduos_apply_tenant_rls('GuardianContactVerificationToken');
SELECT eduos_apply_tenant_rls('StageConfig');
SELECT eduos_apply_tenant_rls('GradeBand');
SELECT eduos_apply_tenant_rls('ResultCorrectionRequest');

-- Prove it took, so a partially-applied migration fails here and not in CI.
DO $$
DECLARE
  unprotected text;
BEGIN
  SELECT string_agg(pc.relname, ', ' ORDER BY pc.relname)
    INTO unprotected
  FROM pg_class pc
  JOIN pg_namespace pn ON pn.oid = pc.relnamespace AND pn.nspname = 'public'
  WHERE pc.relname IN ('TermResult', 'TermResultSubject', 'ClassTermResult', 'PromotionRecord', 'StudentActivationToken', 'GuardianContactVerificationToken', 'StageConfig', 'GradeBand', 'ResultCorrectionRequest')
    AND (NOT pc.relrowsecurity OR NOT pc.relforcerowsecurity
         OR NOT EXISTS (SELECT 1 FROM pg_policies p
                        WHERE p.schemaname = 'public' AND p.tablename = pc.relname
                          AND p.policyname = 'eduos_tenant_isolation'));

  IF unprotected IS NOT NULL THEN
    RAISE EXCEPTION 'RLS still missing on: %', unprotected;
  END IF;
END $$;

