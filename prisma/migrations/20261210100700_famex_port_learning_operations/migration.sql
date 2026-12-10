-- Famex port (Batch 0), 8/9: assignments, live class sessions, and real tables
-- for clinic, library and inventory.
--
-- Famex kept clinic, library and inventory records in JSON files on the
-- application server's disk. That is not ported: there is no RLS, no backup,
-- lost-update races, and the files do not survive a redeploy. These six tables
-- replace it.
--
-- "ClinicVisit" and "MedicalAlert" hold CHILD HEALTH DATA. Access is
-- need-to-know: CLINIC_ROLES in lib/roles.ts, always filtered by schoolId, and
-- never returned to another child's parent or included in exports.
-- recordedByUserId records who wrote each row.
--
-- Uniques are per school ("InventoryAsset"("schoolId","code")). Submissions
-- and join records are academic history: their edges to StudentProfile,
-- SchoolClass and TeacherProfile are ON DELETE RESTRICT.
--
-- Online safety: creates new, empty tables only; no existing table is altered
-- beyond the brief lock taken to add a foreign key reference to it.
--
-- Forward-only. Rollback: drop the ten tables (children first) and three enums.

-- Enums
CREATE TYPE "AssignmentStatus" AS ENUM ('DRAFT', 'PUBLISHED', 'CLOSED');

CREATE TYPE "AssignmentSubmissionStatus" AS ENUM ('SUBMITTED', 'GRADED', 'RETURNED');

CREATE TYPE "VirtualClassSessionStatus" AS ENUM ('SCHEDULED', 'CANCELLED', 'ENDED');

-- New tables
CREATE TABLE "Assignment" (
    "id" TEXT NOT NULL,
    "schoolId" TEXT NOT NULL,
    "classId" TEXT NOT NULL,
    "teacherProfileId" TEXT NOT NULL,
    "subjectName" TEXT NOT NULL,
    "title" TEXT NOT NULL,
    "instructions" TEXT NOT NULL,
    "dueAt" TIMESTAMP(3) NOT NULL,
    "maxScore" INTEGER NOT NULL DEFAULT 10,
    "status" "AssignmentStatus" NOT NULL DEFAULT 'DRAFT',
    "publishedAt" TIMESTAMP(3),
    "createdByUserId" TEXT NOT NULL,
    "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
    "updatedAt" TIMESTAMP(3) NOT NULL,

    CONSTRAINT "Assignment_pkey" PRIMARY KEY ("id")
);

CREATE TABLE "AssignmentSubmission" (
    "id" TEXT NOT NULL,
    "schoolId" TEXT NOT NULL,
    "assignmentId" TEXT NOT NULL,
    "studentProfileId" TEXT NOT NULL,
    "content" TEXT NOT NULL,
    "attachmentUrl" TEXT,
    "status" "AssignmentSubmissionStatus" NOT NULL DEFAULT 'SUBMITTED',
    "score" INTEGER,
    "feedback" TEXT,
    "submittedAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
    "gradedAt" TIMESTAMP(3),
    "gradedByUserId" TEXT,
    "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
    "updatedAt" TIMESTAMP(3) NOT NULL,

    CONSTRAINT "AssignmentSubmission_pkey" PRIMARY KEY ("id")
);

CREATE TABLE "VirtualClassSession" (
    "id" TEXT NOT NULL,
    "schoolId" TEXT NOT NULL,
    "classId" TEXT NOT NULL,
    "teacherProfileId" TEXT NOT NULL,
    "subjectName" TEXT NOT NULL,
    "title" TEXT NOT NULL,
    "description" TEXT,
    "meetingUrl" TEXT NOT NULL,
    "startsAt" TIMESTAMP(3) NOT NULL,
    "endsAt" TIMESTAMP(3) NOT NULL,
    "joinOpensMinutesBefore" INTEGER NOT NULL DEFAULT 10,
    "status" "VirtualClassSessionStatus" NOT NULL DEFAULT 'SCHEDULED',
    "cancelledAt" TIMESTAMP(3),
    "createdByUserId" TEXT NOT NULL,
    "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
    "updatedAt" TIMESTAMP(3) NOT NULL,

    CONSTRAINT "VirtualClassSession_pkey" PRIMARY KEY ("id")
);

CREATE TABLE "VirtualClassJoin" (
    "id" TEXT NOT NULL,
    "schoolId" TEXT NOT NULL,
    "sessionId" TEXT NOT NULL,
    "studentProfileId" TEXT NOT NULL,
    "joinedAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
    "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
    "updatedAt" TIMESTAMP(3) NOT NULL,

    CONSTRAINT "VirtualClassJoin_pkey" PRIMARY KEY ("id")
);

CREATE TABLE "ClinicVisit" (
    "id" TEXT NOT NULL,
    "schoolId" TEXT NOT NULL,
    "personType" TEXT NOT NULL,
    "personId" TEXT NOT NULL,
    "personName" TEXT NOT NULL,
    "presentedAt" TIMESTAMP(3) NOT NULL,
    "complaints" TEXT NOT NULL,
    "treatment" TEXT,
    "medicationGiven" TEXT,
    "referredOut" BOOLEAN NOT NULL DEFAULT false,
    "parentNotified" BOOLEAN NOT NULL DEFAULT false,
    "notes" TEXT,
    "alertUpdated" TEXT,
    "recordedByUserId" TEXT,
    "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
    "updatedAt" TIMESTAMP(3) NOT NULL,

    CONSTRAINT "ClinicVisit_pkey" PRIMARY KEY ("id")
);

CREATE TABLE "MedicalAlert" (
    "id" TEXT NOT NULL,
    "schoolId" TEXT NOT NULL,
    "personType" TEXT NOT NULL,
    "personId" TEXT NOT NULL,
    "personName" TEXT NOT NULL,
    "condition" TEXT NOT NULL,
    "notes" TEXT,
    "recordedByUserId" TEXT,
    "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
    "updatedAt" TIMESTAMP(3) NOT NULL,

    CONSTRAINT "MedicalAlert_pkey" PRIMARY KEY ("id")
);

CREATE TABLE "LibraryBook" (
    "id" TEXT NOT NULL,
    "schoolId" TEXT NOT NULL,
    "title" TEXT NOT NULL,
    "author" TEXT NOT NULL,
    "isbn" TEXT,
    "category" TEXT,
    "copiesTotal" INTEGER NOT NULL DEFAULT 1,
    "shelfLocation" TEXT,
    "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
    "updatedAt" TIMESTAMP(3) NOT NULL,

    CONSTRAINT "LibraryBook_pkey" PRIMARY KEY ("id")
);

CREATE TABLE "LibraryLoan" (
    "id" TEXT NOT NULL,
    "schoolId" TEXT NOT NULL,
    "bookId" TEXT NOT NULL,
    "borrowerType" TEXT NOT NULL,
    "borrowerId" TEXT NOT NULL,
    "borrowerName" TEXT NOT NULL,
    "dueDate" TIMESTAMP(3) NOT NULL,
    "returnedAt" TIMESTAMP(3),
    "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
    "updatedAt" TIMESTAMP(3) NOT NULL,

    CONSTRAINT "LibraryLoan_pkey" PRIMARY KEY ("id")
);

CREATE TABLE "InventoryAsset" (
    "id" TEXT NOT NULL,
    "schoolId" TEXT NOT NULL,
    "name" TEXT NOT NULL,
    "category" TEXT,
    "code" TEXT,
    "location" TEXT,
    "assignedTo" TEXT,
    "condition" TEXT NOT NULL DEFAULT 'GOOD',
    "purchaseDate" TEXT,
    "valueNaira" INTEGER NOT NULL DEFAULT 0,
    "notes" TEXT,
    "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
    "updatedAt" TIMESTAMP(3) NOT NULL,

    CONSTRAINT "InventoryAsset_pkey" PRIMARY KEY ("id")
);

CREATE TABLE "InventoryMovement" (
    "id" TEXT NOT NULL,
    "schoolId" TEXT NOT NULL,
    "assetId" TEXT NOT NULL,
    "action" TEXT NOT NULL,
    "note" TEXT,
    "actorName" TEXT NOT NULL,
    "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
    "updatedAt" TIMESTAMP(3) NOT NULL,

    CONSTRAINT "InventoryMovement_pkey" PRIMARY KEY ("id")
);

-- Indexes
CREATE INDEX "Assignment_schoolId_classId_status_dueAt_idx" ON "Assignment"("schoolId", "classId", "status", "dueAt");

CREATE INDEX "Assignment_teacherProfileId_createdAt_idx" ON "Assignment"("teacherProfileId", "createdAt");

CREATE INDEX "Assignment_schoolId_idx" ON "Assignment"("schoolId");

CREATE INDEX "AssignmentSubmission_schoolId_studentProfileId_submittedAt_idx" ON "AssignmentSubmission"("schoolId", "studentProfileId", "submittedAt");

CREATE INDEX "AssignmentSubmission_assignmentId_status_idx" ON "AssignmentSubmission"("assignmentId", "status");

CREATE INDEX "AssignmentSubmission_schoolId_idx" ON "AssignmentSubmission"("schoolId");

CREATE UNIQUE INDEX "AssignmentSubmission_assignmentId_studentProfileId_key" ON "AssignmentSubmission"("assignmentId", "studentProfileId");

CREATE INDEX "VirtualClassSession_schoolId_classId_startsAt_idx" ON "VirtualClassSession"("schoolId", "classId", "startsAt");

CREATE INDEX "VirtualClassSession_teacherProfileId_startsAt_idx" ON "VirtualClassSession"("teacherProfileId", "startsAt");

CREATE INDEX "VirtualClassSession_schoolId_idx" ON "VirtualClassSession"("schoolId");

CREATE INDEX "VirtualClassJoin_schoolId_studentProfileId_joinedAt_idx" ON "VirtualClassJoin"("schoolId", "studentProfileId", "joinedAt");

CREATE INDEX "VirtualClassJoin_sessionId_idx" ON "VirtualClassJoin"("sessionId");

CREATE INDEX "VirtualClassJoin_schoolId_idx" ON "VirtualClassJoin"("schoolId");

CREATE UNIQUE INDEX "VirtualClassJoin_sessionId_studentProfileId_key" ON "VirtualClassJoin"("sessionId", "studentProfileId");

CREATE INDEX "ClinicVisit_schoolId_presentedAt_idx" ON "ClinicVisit"("schoolId", "presentedAt");

CREATE INDEX "ClinicVisit_schoolId_personId_idx" ON "ClinicVisit"("schoolId", "personId");

CREATE INDEX "MedicalAlert_schoolId_personId_idx" ON "MedicalAlert"("schoolId", "personId");

CREATE INDEX "LibraryBook_schoolId_title_idx" ON "LibraryBook"("schoolId", "title");

CREATE INDEX "LibraryLoan_schoolId_returnedAt_idx" ON "LibraryLoan"("schoolId", "returnedAt");

CREATE INDEX "LibraryLoan_bookId_idx" ON "LibraryLoan"("bookId");

CREATE INDEX "InventoryAsset_schoolId_condition_idx" ON "InventoryAsset"("schoolId", "condition");

CREATE UNIQUE INDEX "InventoryAsset_schoolId_code_key" ON "InventoryAsset"("schoolId", "code");

CREATE INDEX "InventoryMovement_schoolId_createdAt_idx" ON "InventoryMovement"("schoolId", "createdAt");

CREATE INDEX "InventoryMovement_assetId_idx" ON "InventoryMovement"("assetId");

-- Foreign keys
ALTER TABLE "Assignment" ADD CONSTRAINT "Assignment_schoolId_fkey" FOREIGN KEY ("schoolId") REFERENCES "School"("id") ON DELETE CASCADE ON UPDATE CASCADE;

ALTER TABLE "Assignment" ADD CONSTRAINT "Assignment_classId_fkey" FOREIGN KEY ("classId") REFERENCES "SchoolClass"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "Assignment" ADD CONSTRAINT "Assignment_teacherProfileId_fkey" FOREIGN KEY ("teacherProfileId") REFERENCES "TeacherProfile"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "AssignmentSubmission" ADD CONSTRAINT "AssignmentSubmission_schoolId_fkey" FOREIGN KEY ("schoolId") REFERENCES "School"("id") ON DELETE CASCADE ON UPDATE CASCADE;

ALTER TABLE "AssignmentSubmission" ADD CONSTRAINT "AssignmentSubmission_assignmentId_fkey" FOREIGN KEY ("assignmentId") REFERENCES "Assignment"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "AssignmentSubmission" ADD CONSTRAINT "AssignmentSubmission_studentProfileId_fkey" FOREIGN KEY ("studentProfileId") REFERENCES "StudentProfile"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "VirtualClassSession" ADD CONSTRAINT "VirtualClassSession_schoolId_fkey" FOREIGN KEY ("schoolId") REFERENCES "School"("id") ON DELETE CASCADE ON UPDATE CASCADE;

ALTER TABLE "VirtualClassSession" ADD CONSTRAINT "VirtualClassSession_classId_fkey" FOREIGN KEY ("classId") REFERENCES "SchoolClass"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "VirtualClassSession" ADD CONSTRAINT "VirtualClassSession_teacherProfileId_fkey" FOREIGN KEY ("teacherProfileId") REFERENCES "TeacherProfile"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "VirtualClassJoin" ADD CONSTRAINT "VirtualClassJoin_schoolId_fkey" FOREIGN KEY ("schoolId") REFERENCES "School"("id") ON DELETE CASCADE ON UPDATE CASCADE;

ALTER TABLE "VirtualClassJoin" ADD CONSTRAINT "VirtualClassJoin_sessionId_fkey" FOREIGN KEY ("sessionId") REFERENCES "VirtualClassSession"("id") ON DELETE CASCADE ON UPDATE CASCADE;

ALTER TABLE "VirtualClassJoin" ADD CONSTRAINT "VirtualClassJoin_studentProfileId_fkey" FOREIGN KEY ("studentProfileId") REFERENCES "StudentProfile"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "ClinicVisit" ADD CONSTRAINT "ClinicVisit_schoolId_fkey" FOREIGN KEY ("schoolId") REFERENCES "School"("id") ON DELETE CASCADE ON UPDATE CASCADE;

ALTER TABLE "MedicalAlert" ADD CONSTRAINT "MedicalAlert_schoolId_fkey" FOREIGN KEY ("schoolId") REFERENCES "School"("id") ON DELETE CASCADE ON UPDATE CASCADE;

ALTER TABLE "LibraryBook" ADD CONSTRAINT "LibraryBook_schoolId_fkey" FOREIGN KEY ("schoolId") REFERENCES "School"("id") ON DELETE CASCADE ON UPDATE CASCADE;

ALTER TABLE "LibraryLoan" ADD CONSTRAINT "LibraryLoan_schoolId_fkey" FOREIGN KEY ("schoolId") REFERENCES "School"("id") ON DELETE CASCADE ON UPDATE CASCADE;

ALTER TABLE "LibraryLoan" ADD CONSTRAINT "LibraryLoan_bookId_fkey" FOREIGN KEY ("bookId") REFERENCES "LibraryBook"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "InventoryAsset" ADD CONSTRAINT "InventoryAsset_schoolId_fkey" FOREIGN KEY ("schoolId") REFERENCES "School"("id") ON DELETE CASCADE ON UPDATE CASCADE;

ALTER TABLE "InventoryMovement" ADD CONSTRAINT "InventoryMovement_schoolId_fkey" FOREIGN KEY ("schoolId") REFERENCES "School"("id") ON DELETE CASCADE ON UPDATE CASCADE;

ALTER TABLE "InventoryMovement" ADD CONSTRAINT "InventoryMovement_assetId_fkey" FOREIGN KEY ("assetId") REFERENCES "InventoryAsset"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

-- Tenant isolation: every new schoolId table gets the standard policies.
SELECT eduos_apply_tenant_rls('Assignment');
SELECT eduos_apply_tenant_rls('AssignmentSubmission');
SELECT eduos_apply_tenant_rls('VirtualClassSession');
SELECT eduos_apply_tenant_rls('VirtualClassJoin');
SELECT eduos_apply_tenant_rls('ClinicVisit');
SELECT eduos_apply_tenant_rls('MedicalAlert');
SELECT eduos_apply_tenant_rls('LibraryBook');
SELECT eduos_apply_tenant_rls('LibraryLoan');
SELECT eduos_apply_tenant_rls('InventoryAsset');
SELECT eduos_apply_tenant_rls('InventoryMovement');

-- Prove it took, so a partially-applied migration fails here and not in CI.
DO $$
DECLARE
  unprotected text;
BEGIN
  SELECT string_agg(pc.relname, ', ' ORDER BY pc.relname)
    INTO unprotected
  FROM pg_class pc
  JOIN pg_namespace pn ON pn.oid = pc.relnamespace AND pn.nspname = 'public'
  WHERE pc.relname IN ('Assignment', 'AssignmentSubmission', 'VirtualClassSession', 'VirtualClassJoin', 'ClinicVisit', 'MedicalAlert', 'LibraryBook', 'LibraryLoan', 'InventoryAsset', 'InventoryMovement')
    AND (NOT pc.relrowsecurity OR NOT pc.relforcerowsecurity
         OR NOT EXISTS (SELECT 1 FROM pg_policies p
                        WHERE p.schemaname = 'public' AND p.tablename = pc.relname
                          AND p.policyname = 'eduos_tenant_isolation'));

  IF unprotected IS NOT NULL THEN
    RAISE EXCEPTION 'RLS still missing on: %', unprotected;
  END IF;
END $$;

