-- Famex port (Batch 0), 1/9: new values on EXISTING enums, and nothing else.
--
-- PostgreSQL cannot use an enum value in the transaction that added it, and
-- Prisma runs a migration file as one transaction. So the values are added
-- here, alone, and first used by later migrations / application code.
--
--   UserRole            + PROPRIETOR, PRINCIPAL, VICE_PRINCIPAL, LIBRARIAN, NURSE
--   AlertDeliveryStatus + DELIVERED
--   NotificationKind    + CLOCK_IN, CLOCK_IN_LATE, CLOCK_OUT
--
-- Online safety: ALTER TYPE ... ADD VALUE is a catalog-only change. It takes a
-- brief lock on the type, rewrites no table and blocks no reads or writes of
-- rows that use it. No data is changed. IF NOT EXISTS makes it re-runnable.
--
-- Forward-only: PostgreSQL has no DROP VALUE. The values are inert until a row
-- uses them, so leaving them in place is the rollback.

ALTER TYPE "UserRole" ADD VALUE IF NOT EXISTS 'PROPRIETOR';
ALTER TYPE "UserRole" ADD VALUE IF NOT EXISTS 'PRINCIPAL';
ALTER TYPE "UserRole" ADD VALUE IF NOT EXISTS 'VICE_PRINCIPAL';
ALTER TYPE "UserRole" ADD VALUE IF NOT EXISTS 'LIBRARIAN';
ALTER TYPE "UserRole" ADD VALUE IF NOT EXISTS 'NURSE';

ALTER TYPE "AlertDeliveryStatus" ADD VALUE IF NOT EXISTS 'DELIVERED';

ALTER TYPE "NotificationKind" ADD VALUE IF NOT EXISTS 'CLOCK_IN';
ALTER TYPE "NotificationKind" ADD VALUE IF NOT EXISTS 'CLOCK_IN_LATE';
ALTER TYPE "NotificationKind" ADD VALUE IF NOT EXISTS 'CLOCK_OUT';
