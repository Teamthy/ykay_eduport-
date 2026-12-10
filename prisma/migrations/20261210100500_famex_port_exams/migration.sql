-- Famex port (Batch 0), 6/9: offline CBT, built ON EduPortal's immutable exam
-- snapshots (owner decision 2).
--
-- NOT changed: "ExamAttempt"."snapshotId" stays NOT NULL, attempts stay
-- undeletable, "ExamAnswer"."snapshotQuestionId" stays required, and
-- "ExamAttempt"."lastClientSequence" keeps ordering saves. None of the
-- 20261026180000 triggers is altered.
--
-- Added:
--   "ExamAttempt".deliveryMode (ONLINE | OFFLINE | SYNCED), clientAttemptId,
--       offlineStartedAt, offlineEndedAt, resultAdoptedAt, metadata.
--   UNIQUE ("examId", "studentProfileId", "clientAttemptId") - a replayed
--       upload of the same offline sitting hits the unique key instead of
--       creating a second attempt. NULLs are distinct, so every existing
--       (online) attempt is unaffected.
--   "ExamOfflinePacket" - one row per signed packet issued to a student for
--       one "ExamSnapshot". Replay creates the attempt with the packet's
--       snapshotId and links it (attemptId UNIQUE); a trigger refuses a packet
--       whose snapshot is not its exam's, and a link to an attempt on another
--       exam / snapshot / student.
--
-- Online safety:
--   - ADD COLUMN on "ExamAttempt": constant default or nullable, catalog-only.
--     It does not fire the row-level ExamAttempt_snapshot_immutable trigger.
--   - Two CREATE INDEX statements on "ExamAttempt" are non-concurrent and
--     block writes to it while they build. Do not deploy during a live exam
--     sitting; on a table of a few hundred thousand attempts this is seconds.
--   - No data is changed.
--
-- Forward-only. Rollback: drop "ExamOfflinePacket" and its trigger/function,
-- the two indexes, the six columns and the "ExamDeliveryMode" enum.

-- Enums
CREATE TYPE "ExamDeliveryMode" AS ENUM ('ONLINE', 'OFFLINE', 'SYNCED');

-- Existing tables: additive columns (constant defaults only, so no table rewrite)
ALTER TABLE "ExamAttempt" ADD COLUMN     "clientAttemptId" TEXT,
ADD COLUMN     "deliveryMode" "ExamDeliveryMode" NOT NULL DEFAULT 'ONLINE',
ADD COLUMN     "metadata" JSONB,
ADD COLUMN     "offlineEndedAt" TIMESTAMP(3),
ADD COLUMN     "offlineStartedAt" TIMESTAMP(3),
ADD COLUMN     "resultAdoptedAt" TIMESTAMP(3);

-- New tables
CREATE TABLE "ExamOfflinePacket" (
    "id" TEXT NOT NULL,
    "schoolId" TEXT NOT NULL,
    "examId" TEXT NOT NULL,
    "snapshotId" TEXT NOT NULL,
    "studentProfileId" TEXT NOT NULL,
    "issuedToUserId" TEXT NOT NULL,
    "packetHash" TEXT NOT NULL,
    "deviceLabel" TEXT,
    "issuedAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
    "expiresAt" TIMESTAMP(3) NOT NULL,
    "revokedAt" TIMESTAMP(3),
    "revokeReason" TEXT,
    "replayedAt" TIMESTAMP(3),
    "attemptId" TEXT,
    "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
    "updatedAt" TIMESTAMP(3) NOT NULL,

    CONSTRAINT "ExamOfflinePacket_pkey" PRIMARY KEY ("id")
);

-- Indexes
CREATE UNIQUE INDEX "ExamOfflinePacket_packetHash_key" ON "ExamOfflinePacket"("packetHash");

CREATE UNIQUE INDEX "ExamOfflinePacket_attemptId_key" ON "ExamOfflinePacket"("attemptId");

CREATE INDEX "ExamOfflinePacket_schoolId_examId_idx" ON "ExamOfflinePacket"("schoolId", "examId");

CREATE INDEX "ExamOfflinePacket_studentProfileId_examId_expiresAt_idx" ON "ExamOfflinePacket"("studentProfileId", "examId", "expiresAt");

CREATE INDEX "ExamOfflinePacket_snapshotId_idx" ON "ExamOfflinePacket"("snapshotId");

CREATE INDEX "ExamAttempt_studentProfileId_deliveryMode_status_idx" ON "ExamAttempt"("studentProfileId", "deliveryMode", "status");

CREATE UNIQUE INDEX "ExamAttempt_examId_studentProfileId_clientAttemptId_key" ON "ExamAttempt"("examId", "studentProfileId", "clientAttemptId");

-- Foreign keys
ALTER TABLE "ExamOfflinePacket" ADD CONSTRAINT "ExamOfflinePacket_schoolId_fkey" FOREIGN KEY ("schoolId") REFERENCES "School"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "ExamOfflinePacket" ADD CONSTRAINT "ExamOfflinePacket_examId_fkey" FOREIGN KEY ("examId") REFERENCES "Exam"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "ExamOfflinePacket" ADD CONSTRAINT "ExamOfflinePacket_snapshotId_fkey" FOREIGN KEY ("snapshotId") REFERENCES "ExamSnapshot"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "ExamOfflinePacket" ADD CONSTRAINT "ExamOfflinePacket_studentProfileId_fkey" FOREIGN KEY ("studentProfileId") REFERENCES "StudentProfile"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "ExamOfflinePacket" ADD CONSTRAINT "ExamOfflinePacket_attemptId_fkey" FOREIGN KEY ("attemptId") REFERENCES "ExamAttempt"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

-- Tenant isolation: every new schoolId table gets the standard policies.
SELECT eduos_apply_tenant_rls('ExamOfflinePacket');

-- Prove it took, so a partially-applied migration fails here and not in CI.
DO $$
DECLARE
  unprotected text;
BEGIN
  SELECT string_agg(pc.relname, ', ' ORDER BY pc.relname)
    INTO unprotected
  FROM pg_class pc
  JOIN pg_namespace pn ON pn.oid = pc.relnamespace AND pn.nspname = 'public'
  WHERE pc.relname IN ('ExamOfflinePacket')
    AND (NOT pc.relrowsecurity OR NOT pc.relforcerowsecurity
         OR NOT EXISTS (SELECT 1 FROM pg_policies p
                        WHERE p.schemaname = 'public' AND p.tablename = pc.relname
                          AND p.policyname = 'eduos_tenant_isolation'));

  IF unprotected IS NOT NULL THEN
    RAISE EXCEPTION 'RLS still missing on: %', unprotected;
  END IF;
END $$;


-- An offline attempt is pinned to the snapshot its packet was built from.
-- "ExamAttempt"."snapshotId" stays NOT NULL and attempts stay undeletable
-- (ExamAttempt_snapshot_immutable, 20261026180000); this adds the matching
-- rule for the packet link.
CREATE OR REPLACE FUNCTION eduos_exam_offline_packet_guard()
RETURNS trigger
LANGUAGE plpgsql
AS $fn$
DECLARE
  att RECORD;
  snap RECORD;
BEGIN
  IF TG_OP = 'DELETE' THEN
    RAISE EXCEPTION 'Offline exam packets are retained as assessment records';
  END IF;

  IF TG_OP = 'INSERT' THEN
    SELECT "examId", "schoolId" INTO snap FROM public."ExamSnapshot" WHERE "id" = NEW."snapshotId";
    IF snap."examId" IS DISTINCT FROM NEW."examId" OR snap."schoolId" IS DISTINCT FROM NEW."schoolId" THEN
      RAISE EXCEPTION 'An offline packet must be issued for a snapshot of its own exam and school';
    END IF;
  ELSE
    IF OLD."snapshotId" IS DISTINCT FROM NEW."snapshotId"
      OR OLD."examId" IS DISTINCT FROM NEW."examId"
      OR OLD."studentProfileId" IS DISTINCT FROM NEW."studentProfileId"
      OR OLD."schoolId" IS DISTINCT FROM NEW."schoolId"
      OR OLD."packetHash" IS DISTINCT FROM NEW."packetHash" THEN
      RAISE EXCEPTION 'An offline packet cannot be re-pointed at another exam, snapshot or student';
    END IF;
    IF OLD."attemptId" IS NOT NULL AND OLD."attemptId" IS DISTINCT FROM NEW."attemptId" THEN
      RAISE EXCEPTION 'An offline packet that has been replayed cannot be linked to another attempt';
    END IF;
  END IF;

  IF NEW."attemptId" IS NOT NULL THEN
    SELECT "examId", "snapshotId", "studentProfileId" INTO att
    FROM public."ExamAttempt" WHERE "id" = NEW."attemptId";
    IF att."examId" IS DISTINCT FROM NEW."examId"
      OR att."snapshotId" IS DISTINCT FROM NEW."snapshotId"
      OR att."studentProfileId" IS DISTINCT FROM NEW."studentProfileId" THEN
      RAISE EXCEPTION 'A replayed attempt must use the packet''s own exam, snapshot and student';
    END IF;
  END IF;

  RETURN NEW;
END;
$fn$;

CREATE TRIGGER "ExamOfflinePacket_guard" BEFORE INSERT OR UPDATE OR DELETE ON "ExamOfflinePacket"
FOR EACH ROW EXECUTE FUNCTION eduos_exam_offline_packet_guard();
