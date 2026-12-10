-- Famex port (Batch 0), 2/9: SECURITY FIX. Public report verification was keyed
-- on a guessable identifier and was not scoped to a school.
--
-- /verify/report/<reportNumber> showed a child's name, student id, class,
-- average and position to anyone who could guess the number. The number is
-- RC/{year}/T{term}/{studentId}; the student id is printed on ID cards.
--
-- Every card now carries an opaque verificationCode (rc_ + 32 hex chars from
-- gen_random_uuid(): 122 random bits from the server CSPRNG). The public page
-- accepts ONLY the code and filters by the school that owns the host.
--
-- The column has a DATABASE default, so every insert path (the generate route,
-- seeds, scripts, future code) gets a code without having to remember to.
--
-- Online safety, step by step:
--   1. ADD COLUMN nullable, no default      - catalog-only, no rewrite.
--   2. SET DEFAULT                          - catalog-only; new rows get a code.
--   3. UPDATE backfill of existing rows     - row locks only; one row per
--                                             student per term, no rewrite.
--   4. SET NOT NULL                         - a validating scan under ACCESS
--                                             EXCLUSIVE; unavoidable, brief
--                                             (milliseconds for tens of
--                                             thousands of cards).
--   5. CREATE UNIQUE INDEX (non-concurrent, because a Prisma migration is one
--      transaction) - blocks writes to "ReportCard" while it builds; same size
--      argument as 4.
-- No existing data is changed or lost; reportNumber is untouched.
--
-- Forward-only. Rollback: DROP INDEX "ReportCard_verificationCode_key";
--   ALTER TABLE "ReportCard" DROP COLUMN "verificationCode";  (and redeploy the
--   previous build - which would also re-open the hole.)

ALTER TABLE "ReportCard" ADD COLUMN "verificationCode" TEXT;

ALTER TABLE "ReportCard" ALTER COLUMN "verificationCode"
  SET DEFAULT ('rc_'::text || replace((gen_random_uuid())::text, '-'::text, ''::text));

UPDATE "ReportCard"
SET "verificationCode" = 'rc_' || replace(gen_random_uuid()::text, '-', '')
WHERE "verificationCode" IS NULL;

ALTER TABLE "ReportCard" ALTER COLUMN "verificationCode" SET NOT NULL;

CREATE UNIQUE INDEX "ReportCard_verificationCode_key" ON "ReportCard"("verificationCode");
