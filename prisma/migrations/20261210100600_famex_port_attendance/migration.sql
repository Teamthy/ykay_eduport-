-- Famex port (Batch 0), 7/9: student GPS clock-in, daily QR attendance
-- sessions, and coordinates on staff attendance events.
--
-- Staff geofencing keeps EduPortal's own columns ("geofenceVerified",
-- "distanceFromCampusMeters", "locationAccuracyMeters" and the "School"
-- campus* / geofence* columns). Only the raw coordinates are added, for the
-- admin map and spoof detection. "StudentClockEvent" is a new table and uses
-- Famex's column names.
--
-- Online safety: two nullable columns on "StaffAttendanceEvent"
-- (catalog-only); two new empty tables. No data is changed.
--
-- Forward-only. Rollback: drop the two tables, two columns and two enums.

-- Enums
CREATE TYPE "StudentClockEventType" AS ENUM ('CHECK_IN', 'CHECK_OUT');

CREATE TYPE "DailyAttendanceStatus" AS ENUM ('OPEN', 'CLOSED');

-- Existing tables: additive columns (constant defaults only, so no table rewrite)
ALTER TABLE "StaffAttendanceEvent" ADD COLUMN     "geoLatitude" DECIMAL(9,6),
ADD COLUMN     "geoLongitude" DECIMAL(9,6);

-- New tables
CREATE TABLE "DailyAttendanceSession" (
    "id" TEXT NOT NULL,
    "schoolId" TEXT NOT NULL,
    "workDate" DATE NOT NULL,
    "status" "DailyAttendanceStatus" NOT NULL DEFAULT 'OPEN',
    "openedAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
    "openedByUserId" TEXT,
    "closedAt" TIMESTAMP(3),
    "closedByUserId" TEXT,
    "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
    "updatedAt" TIMESTAMP(3) NOT NULL,

    CONSTRAINT "DailyAttendanceSession_pkey" PRIMARY KEY ("id")
);

CREATE TABLE "StudentClockEvent" (
    "id" TEXT NOT NULL,
    "schoolId" TEXT NOT NULL,
    "studentProfileId" TEXT NOT NULL,
    "eventType" "StudentClockEventType" NOT NULL,
    "clockedAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
    "isLate" BOOLEAN NOT NULL DEFAULT false,
    "lateMinutes" INTEGER NOT NULL DEFAULT 0,
    "source" TEXT NOT NULL DEFAULT 'GPS',
    "scannerUserId" TEXT,
    "note" TEXT,
    "workDate" DATE NOT NULL,
    "geoLatitude" DECIMAL(9,6),
    "geoLongitude" DECIMAL(9,6),
    "geoAccuracyM" DECIMAL(8,2),
    "geoDistanceM" INTEGER,
    "geoWithinFence" BOOLEAN,
    "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,

    CONSTRAINT "StudentClockEvent_pkey" PRIMARY KEY ("id")
);

-- Indexes
CREATE INDEX "DailyAttendanceSession_schoolId_status_workDate_idx" ON "DailyAttendanceSession"("schoolId", "status", "workDate");

CREATE UNIQUE INDEX "DailyAttendanceSession_schoolId_workDate_key" ON "DailyAttendanceSession"("schoolId", "workDate");

CREATE INDEX "StudentClockEvent_schoolId_workDate_idx" ON "StudentClockEvent"("schoolId", "workDate");

CREATE INDEX "StudentClockEvent_studentProfileId_workDate_idx" ON "StudentClockEvent"("studentProfileId", "workDate");

CREATE INDEX "StudentClockEvent_schoolId_eventType_clockedAt_idx" ON "StudentClockEvent"("schoolId", "eventType", "clockedAt");

-- Foreign keys
ALTER TABLE "DailyAttendanceSession" ADD CONSTRAINT "DailyAttendanceSession_schoolId_fkey" FOREIGN KEY ("schoolId") REFERENCES "School"("id") ON DELETE CASCADE ON UPDATE CASCADE;

ALTER TABLE "StudentClockEvent" ADD CONSTRAINT "StudentClockEvent_schoolId_fkey" FOREIGN KEY ("schoolId") REFERENCES "School"("id") ON DELETE CASCADE ON UPDATE CASCADE;

ALTER TABLE "StudentClockEvent" ADD CONSTRAINT "StudentClockEvent_studentProfileId_fkey" FOREIGN KEY ("studentProfileId") REFERENCES "StudentProfile"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

-- Tenant isolation: every new schoolId table gets the standard policies.
SELECT eduos_apply_tenant_rls('DailyAttendanceSession');
SELECT eduos_apply_tenant_rls('StudentClockEvent');

-- Prove it took, so a partially-applied migration fails here and not in CI.
DO $$
DECLARE
  unprotected text;
BEGIN
  SELECT string_agg(pc.relname, ', ' ORDER BY pc.relname)
    INTO unprotected
  FROM pg_class pc
  JOIN pg_namespace pn ON pn.oid = pc.relnamespace AND pn.nspname = 'public'
  WHERE pc.relname IN ('DailyAttendanceSession', 'StudentClockEvent')
    AND (NOT pc.relrowsecurity OR NOT pc.relforcerowsecurity
         OR NOT EXISTS (SELECT 1 FROM pg_policies p
                        WHERE p.schemaname = 'public' AND p.tablename = pc.relname
                          AND p.policyname = 'eduos_tenant_isolation'));

  IF unprotected IS NOT NULL THEN
    RAISE EXCEPTION 'RLS still missing on: %', unprotected;
  END IF;
END $$;

