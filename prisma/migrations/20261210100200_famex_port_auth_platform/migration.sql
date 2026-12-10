-- Famex port (Batch 0), 3/9: auth kernel + platform switches.
--
--   User.mfaEnabled / mfaSecretEncrypted / mfaEnrolledAt / mfaLastTotpStep
--       Opt-in TOTP. Nobody is enrolled by this migration and nothing requires
--       enrolment, so no existing account (super admins included) is locked
--       out. mfaLastTotpStep is the replay guard: a time-step is accepted once.
--   MfaRecoveryCode  - single-use recovery codes (SHA-256 hashes only).
--   School.settings  - typed per-school settings (lib/settings.ts).
--   School.moduleOverrides - platform-set module switches that requireModule()
--       enforces. NULL for every existing school = every module enabled. The
--       older School.modules column is NOT read for enforcement, so a `false`
--       written there before this release (when switches were decoration) does
--       not start blocking APIs on deploy.
--   School.whatsappPhoneNumberId - routes an inbound WhatsApp webhook to one
--       school; unique because one Meta number belongs to one school.
--
-- Online safety: every ADD COLUMN is nullable or has a constant default
-- (catalog-only, no rewrite). The unique index on the new, all-NULL
-- School.whatsappPhoneNumberId builds instantly. No data is changed.
--
-- Forward-only. Rollback: DROP TABLE "MfaRecoveryCode"; drop the added columns.

-- Existing tables: additive columns (constant defaults only, so no table rewrite)
ALTER TABLE "School" ADD COLUMN     "moduleOverrides" JSONB,
ADD COLUMN     "settings" JSONB,
ADD COLUMN     "whatsappPhoneNumberId" TEXT;

ALTER TABLE "User" ADD COLUMN     "mfaEnabled" BOOLEAN NOT NULL DEFAULT false,
ADD COLUMN     "mfaEnrolledAt" TIMESTAMP(3),
ADD COLUMN     "mfaLastTotpStep" INTEGER,
ADD COLUMN     "mfaSecretEncrypted" TEXT;

-- New tables
CREATE TABLE "MfaRecoveryCode" (
    "id" TEXT NOT NULL,
    "schoolId" TEXT NOT NULL,
    "userId" TEXT NOT NULL,
    "codeHash" TEXT NOT NULL,
    "usedAt" TIMESTAMP(3),
    "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,

    CONSTRAINT "MfaRecoveryCode_pkey" PRIMARY KEY ("id")
);

-- Indexes
CREATE INDEX "MfaRecoveryCode_userId_usedAt_idx" ON "MfaRecoveryCode"("userId", "usedAt");

CREATE INDEX "MfaRecoveryCode_schoolId_idx" ON "MfaRecoveryCode"("schoolId");

CREATE UNIQUE INDEX "School_whatsappPhoneNumberId_key" ON "School"("whatsappPhoneNumberId");

-- Foreign keys
ALTER TABLE "MfaRecoveryCode" ADD CONSTRAINT "MfaRecoveryCode_schoolId_fkey" FOREIGN KEY ("schoolId") REFERENCES "School"("id") ON DELETE CASCADE ON UPDATE CASCADE;

ALTER TABLE "MfaRecoveryCode" ADD CONSTRAINT "MfaRecoveryCode_userId_fkey" FOREIGN KEY ("userId") REFERENCES "User"("id") ON DELETE CASCADE ON UPDATE CASCADE;

-- Tenant isolation: every new schoolId table gets the standard policies.
SELECT eduos_apply_tenant_rls('MfaRecoveryCode');

-- Prove it took, so a partially-applied migration fails here and not in CI.
DO $$
DECLARE
  unprotected text;
BEGIN
  SELECT string_agg(pc.relname, ', ' ORDER BY pc.relname)
    INTO unprotected
  FROM pg_class pc
  JOIN pg_namespace pn ON pn.oid = pc.relnamespace AND pn.nspname = 'public'
  WHERE pc.relname IN ('MfaRecoveryCode')
    AND (NOT pc.relrowsecurity OR NOT pc.relforcerowsecurity
         OR NOT EXISTS (SELECT 1 FROM pg_policies p
                        WHERE p.schemaname = 'public' AND p.tablename = pc.relname
                          AND p.policyname = 'eduos_tenant_isolation'));

  IF unprotected IS NOT NULL THEN
    RAISE EXCEPTION 'RLS still missing on: %', unprotected;
  END IF;
END $$;

