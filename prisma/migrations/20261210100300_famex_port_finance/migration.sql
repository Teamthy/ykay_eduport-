-- Famex port (Batch 0), 4/9: finance - double-entry ledger, discounts, refunds,
-- credits, gateway settlements, instalment plans, document numbering, expense
-- maker-checker.
--
-- DESIGN RULE (owner decision 1): "FeePayment" STAYS APPEND-ONLY. Its
-- FeePayment_immutable trigger is not touched and no column is added to it.
-- Famex mutated FeePayment in place in five places; here each becomes a new
-- row somewhere else:
--   refund / reversal    -> "FeeRefund" (the request, mutable PENDING ->
--                           APPROVED/REJECTED) + an appended
--                           "FeePaymentCorrection" (FeeRefund.correctionId) +
--                           a ledger counter-journal, one transaction.
--   settlement matching  -> "GatewaySettlementPayment" (paymentId UNIQUE)
--                           instead of FeePayment.settlementId.
--   credit application   -> "FeeCreditApplication" rows.
--   PENDING_REVIEW flips -> stay in "FeePaymentAttempt"; a FeePayment is only
--                           ever inserted as a completed fact.
--   "REFUNDED" status    -> derived from the corrections, never written.
-- See the "Batch 0 decisions" section of the port plan.
--
-- Money columns: ledger and settlement amounts are BIGINT kobo from the start
-- (a Famex audit found INT4 kobo overflows at NGN 21.4m). Whole-naira document
-- columns stay INTEGER like the FeeInvoice / FeePayment columns they add up to.
--
-- Foreign keys on money history are ON DELETE RESTRICT, including to "School".
--
-- CHANGE TO AN EXISTING CONTROL: the unique index on
-- "FeePaymentCorrection"("paymentId") is dropped so a payment can carry more
-- than one partial reversal. It is replaced, in this same migration, by the
-- FeePaymentCorrection_guard trigger (total corrections <= payment amount, at
-- most one VOID, same school and invoice). Existing rows already satisfy it.
--
-- Online safety:
--   - ADD COLUMN on "Expense" / "FeeInvoice": constant defaults, catalog-only.
--   - CREATE INDEX "Expense_schoolId_voidedAt_idx": non-concurrent, blocks
--     writes to "Expense" while it builds (small table).
--   - DROP INDEX on "FeePaymentCorrection": instant.
--   - Everything else creates new, empty tables.
--   - No backfill: the ledger starts empty. Opening balances and
--     DocumentSequence seeds are per-school DATA, posted by the finance batch's
--     `ledger:backfill` script through the posting service, not guessed here.
--
-- Forward-only. Rollback (lossless while the new tables are empty): drop the
-- triggers and functions created below, the new tables (children first), the
-- nine enums, the added columns, and recreate
--   CREATE UNIQUE INDEX "FeePaymentCorrection_paymentId_key" ON "FeePaymentCorrection"("paymentId");

-- Enums
CREATE TYPE "FeeInstalmentPlanStatus" AS ENUM ('ACTIVE', 'COMPLETED', 'CANCELLED');

CREATE TYPE "LedgerAccountType" AS ENUM ('ASSET', 'LIABILITY', 'EQUITY', 'INCOME', 'EXPENSE');

CREATE TYPE "LedgerSourceType" AS ENUM ('OPENING_BALANCE', 'FEE_INVOICE', 'FEE_PAYMENT', 'FEE_CREDIT', 'FEE_DISCOUNT', 'FEE_REFUND', 'FEE_TRANSFER', 'GATEWAY_SETTLEMENT', 'EXPENSE', 'EXPENSE_VOID', 'MANUAL_ADJUSTMENT', 'FEE_PAYMENT_CORRECTION', 'ADMISSION_PAYMENT');

CREATE TYPE "FeeDiscountKind" AS ENUM ('DISCOUNT', 'SCHOLARSHIP', 'BURSARY', 'WAIVER');

CREATE TYPE "FeeDiscountStatus" AS ENUM ('PENDING', 'APPROVED', 'REJECTED');

CREATE TYPE "FeeRefundStatus" AS ENUM ('PENDING', 'APPROVED', 'REJECTED');

CREATE TYPE "FeeCreditStatus" AS ENUM ('OPEN', 'PARTIALLY_APPLIED', 'APPLIED');

CREATE TYPE "GatewaySettlementStatus" AS ENUM ('RECORDED', 'PARTIALLY_MATCHED', 'MATCHED');

CREATE TYPE "ExpenseApprovalStatus" AS ENUM ('PENDING_APPROVAL', 'APPROVED');

-- Existing tables: additive columns (constant defaults only, so no table rewrite)
DROP INDEX "FeePaymentCorrection_paymentId_key";

ALTER TABLE "Expense" ADD COLUMN     "approvalStatus" "ExpenseApprovalStatus" NOT NULL DEFAULT 'APPROVED',
ADD COLUMN     "approvedAt" TIMESTAMP(3),
ADD COLUMN     "approvedByUserId" TEXT,
ADD COLUMN     "voidReason" TEXT,
ADD COLUMN     "voidedAt" TIMESTAMP(3),
ADD COLUMN     "voidedByUserId" TEXT;

ALTER TABLE "FeeInvoice" ADD COLUMN     "amountCredited" INTEGER NOT NULL DEFAULT 0,
ADD COLUMN     "amountDiscounted" INTEGER NOT NULL DEFAULT 0;

-- New tables
CREATE TABLE "LedgerAccount" (
    "id" TEXT NOT NULL,
    "schoolId" TEXT NOT NULL,
    "code" TEXT NOT NULL,
    "name" TEXT NOT NULL,
    "type" "LedgerAccountType" NOT NULL,
    "systemKey" TEXT,
    "isActive" BOOLEAN NOT NULL DEFAULT true,
    "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
    "updatedAt" TIMESTAMP(3) NOT NULL,

    CONSTRAINT "LedgerAccount_pkey" PRIMARY KEY ("id")
);

CREATE TABLE "LedgerJournal" (
    "id" TEXT NOT NULL,
    "schoolId" TEXT NOT NULL,
    "number" TEXT NOT NULL,
    "postedAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
    "description" TEXT NOT NULL,
    "sourceType" "LedgerSourceType" NOT NULL,
    "sourceId" TEXT,
    "actorUserId" TEXT,
    "idempotencyKey" TEXT,
    "reversesJournalId" TEXT,
    "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,

    CONSTRAINT "LedgerJournal_pkey" PRIMARY KEY ("id")
);

CREATE TABLE "LedgerLine" (
    "id" TEXT NOT NULL,
    "schoolId" TEXT NOT NULL,
    "journalId" TEXT NOT NULL,
    "accountId" TEXT NOT NULL,
    "amount" BIGINT NOT NULL,
    "memo" TEXT,
    "studentProfileId" TEXT,
    "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,

    CONSTRAINT "LedgerLine_pkey" PRIMARY KEY ("id")
);

CREATE TABLE "FeeDiscount" (
    "id" TEXT NOT NULL,
    "schoolId" TEXT NOT NULL,
    "invoiceId" TEXT NOT NULL,
    "studentProfileId" TEXT NOT NULL,
    "kind" "FeeDiscountKind" NOT NULL,
    "amountNaira" INTEGER NOT NULL,
    "reason" TEXT NOT NULL,
    "status" "FeeDiscountStatus" NOT NULL DEFAULT 'PENDING',
    "requestedByUserId" TEXT NOT NULL,
    "approvedByUserId" TEXT,
    "approvedAt" TIMESTAMP(3),
    "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
    "updatedAt" TIMESTAMP(3) NOT NULL,

    CONSTRAINT "FeeDiscount_pkey" PRIMARY KEY ("id")
);

CREATE TABLE "FeeRefund" (
    "id" TEXT NOT NULL,
    "schoolId" TEXT NOT NULL,
    "paymentId" TEXT NOT NULL,
    "invoiceId" TEXT NOT NULL,
    "studentProfileId" TEXT NOT NULL,
    "amountNaira" INTEGER NOT NULL,
    "reason" TEXT NOT NULL,
    "status" "FeeRefundStatus" NOT NULL DEFAULT 'PENDING',
    "requestedByUserId" TEXT,
    "approvedByUserId" TEXT,
    "approvedAt" TIMESTAMP(3),
    "providerEventId" TEXT,
    "correctionId" TEXT,
    "proofReference" TEXT,
    "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
    "updatedAt" TIMESTAMP(3) NOT NULL,

    CONSTRAINT "FeeRefund_pkey" PRIMARY KEY ("id")
);

CREATE TABLE "FeeCredit" (
    "id" TEXT NOT NULL,
    "schoolId" TEXT NOT NULL,
    "studentProfileId" TEXT NOT NULL,
    "parentProfileId" TEXT,
    "amountNaira" INTEGER NOT NULL,
    "amountRemainingNaira" INTEGER NOT NULL,
    "status" "FeeCreditStatus" NOT NULL DEFAULT 'OPEN',
    "sourcePaymentId" TEXT,
    "sourceCreditId" TEXT,
    "createdByUserId" TEXT,
    "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
    "updatedAt" TIMESTAMP(3) NOT NULL,

    CONSTRAINT "FeeCredit_pkey" PRIMARY KEY ("id")
);

CREATE TABLE "GatewaySettlement" (
    "id" TEXT NOT NULL,
    "schoolId" TEXT NOT NULL,
    "provider" TEXT NOT NULL DEFAULT 'PAYSTACK',
    "reference" TEXT NOT NULL,
    "settledAt" TIMESTAMP(3) NOT NULL,
    "grossKobo" BIGINT NOT NULL,
    "chargesKobo" BIGINT NOT NULL DEFAULT 0,
    "netKobo" BIGINT NOT NULL,
    "matchedKobo" BIGINT NOT NULL DEFAULT 0,
    "status" "GatewaySettlementStatus" NOT NULL DEFAULT 'RECORDED',
    "recordedByUserId" TEXT,
    "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
    "updatedAt" TIMESTAMP(3) NOT NULL,

    CONSTRAINT "GatewaySettlement_pkey" PRIMARY KEY ("id")
);

CREATE TABLE "DocumentSequence" (
    "id" TEXT NOT NULL,
    "schoolId" TEXT NOT NULL,
    "kind" TEXT NOT NULL,
    "nextValue" INTEGER NOT NULL DEFAULT 1,

    CONSTRAINT "DocumentSequence_pkey" PRIMARY KEY ("id")
);

CREATE TABLE "FeeInstalmentPlan" (
    "id" TEXT NOT NULL,
    "schoolId" TEXT NOT NULL,
    "invoiceId" TEXT NOT NULL,
    "studentProfileId" TEXT NOT NULL,
    "status" "FeeInstalmentPlanStatus" NOT NULL DEFAULT 'ACTIVE',
    "totalScheduledNaira" INTEGER NOT NULL,
    "reason" TEXT,
    "createdByUserId" TEXT NOT NULL,
    "cancelledByUserId" TEXT,
    "cancelledAt" TIMESTAMP(3),
    "cancelReason" TEXT,
    "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
    "updatedAt" TIMESTAMP(3) NOT NULL,

    CONSTRAINT "FeeInstalmentPlan_pkey" PRIMARY KEY ("id")
);

CREATE TABLE "FeeInstalment" (
    "id" TEXT NOT NULL,
    "schoolId" TEXT NOT NULL,
    "planId" TEXT NOT NULL,
    "sequence" INTEGER NOT NULL,
    "dueDate" TIMESTAMP(3) NOT NULL,
    "amountNaira" INTEGER NOT NULL,
    "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
    "updatedAt" TIMESTAMP(3) NOT NULL,

    CONSTRAINT "FeeInstalment_pkey" PRIMARY KEY ("id")
);

CREATE TABLE "GatewaySettlementPayment" (
    "id" TEXT NOT NULL,
    "schoolId" TEXT NOT NULL,
    "settlementId" TEXT NOT NULL,
    "paymentId" TEXT NOT NULL,
    "amountKobo" BIGINT NOT NULL,
    "matchedByUserId" TEXT,
    "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,

    CONSTRAINT "GatewaySettlementPayment_pkey" PRIMARY KEY ("id")
);

CREATE TABLE "FeeCreditApplication" (
    "id" TEXT NOT NULL,
    "schoolId" TEXT NOT NULL,
    "creditId" TEXT NOT NULL,
    "invoiceId" TEXT NOT NULL,
    "amountNaira" INTEGER NOT NULL,
    "appliedByUserId" TEXT,
    "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,

    CONSTRAINT "FeeCreditApplication_pkey" PRIMARY KEY ("id")
);

-- Indexes
CREATE INDEX "LedgerAccount_schoolId_type_idx" ON "LedgerAccount"("schoolId", "type");

CREATE UNIQUE INDEX "LedgerAccount_schoolId_code_key" ON "LedgerAccount"("schoolId", "code");

CREATE UNIQUE INDEX "LedgerAccount_schoolId_systemKey_key" ON "LedgerAccount"("schoolId", "systemKey");

CREATE UNIQUE INDEX "LedgerJournal_reversesJournalId_key" ON "LedgerJournal"("reversesJournalId");

CREATE INDEX "LedgerJournal_schoolId_postedAt_idx" ON "LedgerJournal"("schoolId", "postedAt");

CREATE INDEX "LedgerJournal_schoolId_sourceType_sourceId_idx" ON "LedgerJournal"("schoolId", "sourceType", "sourceId");

CREATE UNIQUE INDEX "LedgerJournal_schoolId_number_key" ON "LedgerJournal"("schoolId", "number");

CREATE UNIQUE INDEX "LedgerJournal_schoolId_idempotencyKey_key" ON "LedgerJournal"("schoolId", "idempotencyKey");

CREATE INDEX "LedgerLine_schoolId_accountId_idx" ON "LedgerLine"("schoolId", "accountId");

CREATE INDEX "LedgerLine_journalId_idx" ON "LedgerLine"("journalId");

CREATE INDEX "LedgerLine_schoolId_studentProfileId_idx" ON "LedgerLine"("schoolId", "studentProfileId");

CREATE INDEX "FeeDiscount_schoolId_status_idx" ON "FeeDiscount"("schoolId", "status");

CREATE INDEX "FeeDiscount_invoiceId_idx" ON "FeeDiscount"("invoiceId");

CREATE UNIQUE INDEX "FeeRefund_providerEventId_key" ON "FeeRefund"("providerEventId");

CREATE UNIQUE INDEX "FeeRefund_correctionId_key" ON "FeeRefund"("correctionId");

CREATE INDEX "FeeRefund_schoolId_status_idx" ON "FeeRefund"("schoolId", "status");

CREATE INDEX "FeeRefund_paymentId_idx" ON "FeeRefund"("paymentId");

CREATE INDEX "FeeCredit_schoolId_studentProfileId_status_idx" ON "FeeCredit"("schoolId", "studentProfileId", "status");

CREATE INDEX "FeeCredit_schoolId_status_idx" ON "FeeCredit"("schoolId", "status");

CREATE INDEX "FeeCredit_sourcePaymentId_idx" ON "FeeCredit"("sourcePaymentId");

CREATE INDEX "GatewaySettlement_schoolId_settledAt_idx" ON "GatewaySettlement"("schoolId", "settledAt");

CREATE UNIQUE INDEX "GatewaySettlement_schoolId_reference_key" ON "GatewaySettlement"("schoolId", "reference");

CREATE UNIQUE INDEX "DocumentSequence_schoolId_kind_key" ON "DocumentSequence"("schoolId", "kind");

CREATE INDEX "FeeInstalmentPlan_schoolId_status_idx" ON "FeeInstalmentPlan"("schoolId", "status");

CREATE INDEX "FeeInstalmentPlan_invoiceId_status_idx" ON "FeeInstalmentPlan"("invoiceId", "status");

CREATE INDEX "FeeInstalment_schoolId_dueDate_idx" ON "FeeInstalment"("schoolId", "dueDate");

CREATE INDEX "FeeInstalment_planId_idx" ON "FeeInstalment"("planId");

CREATE UNIQUE INDEX "FeeInstalment_planId_sequence_key" ON "FeeInstalment"("planId", "sequence");

CREATE UNIQUE INDEX "GatewaySettlementPayment_paymentId_key" ON "GatewaySettlementPayment"("paymentId");

CREATE INDEX "GatewaySettlementPayment_schoolId_settlementId_idx" ON "GatewaySettlementPayment"("schoolId", "settlementId");

CREATE INDEX "GatewaySettlementPayment_settlementId_idx" ON "GatewaySettlementPayment"("settlementId");

CREATE INDEX "FeeCreditApplication_schoolId_createdAt_idx" ON "FeeCreditApplication"("schoolId", "createdAt");

CREATE INDEX "FeeCreditApplication_creditId_idx" ON "FeeCreditApplication"("creditId");

CREATE INDEX "FeeCreditApplication_invoiceId_idx" ON "FeeCreditApplication"("invoiceId");

CREATE INDEX "Expense_schoolId_voidedAt_idx" ON "Expense"("schoolId", "voidedAt");

-- Foreign keys
ALTER TABLE "LedgerAccount" ADD CONSTRAINT "LedgerAccount_schoolId_fkey" FOREIGN KEY ("schoolId") REFERENCES "School"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "LedgerJournal" ADD CONSTRAINT "LedgerJournal_schoolId_fkey" FOREIGN KEY ("schoolId") REFERENCES "School"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "LedgerJournal" ADD CONSTRAINT "LedgerJournal_reversesJournalId_fkey" FOREIGN KEY ("reversesJournalId") REFERENCES "LedgerJournal"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "LedgerLine" ADD CONSTRAINT "LedgerLine_schoolId_fkey" FOREIGN KEY ("schoolId") REFERENCES "School"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "LedgerLine" ADD CONSTRAINT "LedgerLine_journalId_fkey" FOREIGN KEY ("journalId") REFERENCES "LedgerJournal"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "LedgerLine" ADD CONSTRAINT "LedgerLine_accountId_fkey" FOREIGN KEY ("accountId") REFERENCES "LedgerAccount"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "LedgerLine" ADD CONSTRAINT "LedgerLine_studentProfileId_fkey" FOREIGN KEY ("studentProfileId") REFERENCES "StudentProfile"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "FeeDiscount" ADD CONSTRAINT "FeeDiscount_schoolId_fkey" FOREIGN KEY ("schoolId") REFERENCES "School"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "FeeDiscount" ADD CONSTRAINT "FeeDiscount_invoiceId_fkey" FOREIGN KEY ("invoiceId") REFERENCES "FeeInvoice"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "FeeDiscount" ADD CONSTRAINT "FeeDiscount_studentProfileId_fkey" FOREIGN KEY ("studentProfileId") REFERENCES "StudentProfile"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "FeeRefund" ADD CONSTRAINT "FeeRefund_schoolId_fkey" FOREIGN KEY ("schoolId") REFERENCES "School"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "FeeRefund" ADD CONSTRAINT "FeeRefund_invoiceId_fkey" FOREIGN KEY ("invoiceId") REFERENCES "FeeInvoice"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "FeeRefund" ADD CONSTRAINT "FeeRefund_paymentId_fkey" FOREIGN KEY ("paymentId") REFERENCES "FeePayment"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "FeeRefund" ADD CONSTRAINT "FeeRefund_studentProfileId_fkey" FOREIGN KEY ("studentProfileId") REFERENCES "StudentProfile"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "FeeRefund" ADD CONSTRAINT "FeeRefund_correctionId_fkey" FOREIGN KEY ("correctionId") REFERENCES "FeePaymentCorrection"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "FeeCredit" ADD CONSTRAINT "FeeCredit_schoolId_fkey" FOREIGN KEY ("schoolId") REFERENCES "School"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "FeeCredit" ADD CONSTRAINT "FeeCredit_studentProfileId_fkey" FOREIGN KEY ("studentProfileId") REFERENCES "StudentProfile"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "FeeCredit" ADD CONSTRAINT "FeeCredit_parentProfileId_fkey" FOREIGN KEY ("parentProfileId") REFERENCES "ParentProfile"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "FeeCredit" ADD CONSTRAINT "FeeCredit_sourcePaymentId_fkey" FOREIGN KEY ("sourcePaymentId") REFERENCES "FeePayment"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "FeeCredit" ADD CONSTRAINT "FeeCredit_sourceCreditId_fkey" FOREIGN KEY ("sourceCreditId") REFERENCES "FeeCredit"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "GatewaySettlement" ADD CONSTRAINT "GatewaySettlement_schoolId_fkey" FOREIGN KEY ("schoolId") REFERENCES "School"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "DocumentSequence" ADD CONSTRAINT "DocumentSequence_schoolId_fkey" FOREIGN KEY ("schoolId") REFERENCES "School"("id") ON DELETE CASCADE ON UPDATE CASCADE;

ALTER TABLE "FeeInstalmentPlan" ADD CONSTRAINT "FeeInstalmentPlan_schoolId_fkey" FOREIGN KEY ("schoolId") REFERENCES "School"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "FeeInstalmentPlan" ADD CONSTRAINT "FeeInstalmentPlan_invoiceId_fkey" FOREIGN KEY ("invoiceId") REFERENCES "FeeInvoice"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "FeeInstalmentPlan" ADD CONSTRAINT "FeeInstalmentPlan_studentProfileId_fkey" FOREIGN KEY ("studentProfileId") REFERENCES "StudentProfile"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "FeeInstalment" ADD CONSTRAINT "FeeInstalment_schoolId_fkey" FOREIGN KEY ("schoolId") REFERENCES "School"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "FeeInstalment" ADD CONSTRAINT "FeeInstalment_planId_fkey" FOREIGN KEY ("planId") REFERENCES "FeeInstalmentPlan"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "GatewaySettlementPayment" ADD CONSTRAINT "GatewaySettlementPayment_schoolId_fkey" FOREIGN KEY ("schoolId") REFERENCES "School"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "GatewaySettlementPayment" ADD CONSTRAINT "GatewaySettlementPayment_settlementId_fkey" FOREIGN KEY ("settlementId") REFERENCES "GatewaySettlement"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "GatewaySettlementPayment" ADD CONSTRAINT "GatewaySettlementPayment_paymentId_fkey" FOREIGN KEY ("paymentId") REFERENCES "FeePayment"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "FeeCreditApplication" ADD CONSTRAINT "FeeCreditApplication_schoolId_fkey" FOREIGN KEY ("schoolId") REFERENCES "School"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "FeeCreditApplication" ADD CONSTRAINT "FeeCreditApplication_creditId_fkey" FOREIGN KEY ("creditId") REFERENCES "FeeCredit"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "FeeCreditApplication" ADD CONSTRAINT "FeeCreditApplication_invoiceId_fkey" FOREIGN KEY ("invoiceId") REFERENCES "FeeInvoice"("id") ON DELETE RESTRICT ON UPDATE CASCADE;

-- Tenant isolation: every new schoolId table gets the standard policies.
SELECT eduos_apply_tenant_rls('LedgerAccount');
SELECT eduos_apply_tenant_rls('LedgerJournal');
SELECT eduos_apply_tenant_rls('LedgerLine');
SELECT eduos_apply_tenant_rls('FeeDiscount');
SELECT eduos_apply_tenant_rls('FeeRefund');
SELECT eduos_apply_tenant_rls('FeeCredit');
SELECT eduos_apply_tenant_rls('GatewaySettlement');
SELECT eduos_apply_tenant_rls('DocumentSequence');
SELECT eduos_apply_tenant_rls('FeeInstalmentPlan');
SELECT eduos_apply_tenant_rls('FeeInstalment');
SELECT eduos_apply_tenant_rls('GatewaySettlementPayment');
SELECT eduos_apply_tenant_rls('FeeCreditApplication');

-- Prove it took, so a partially-applied migration fails here and not in CI.
DO $$
DECLARE
  unprotected text;
BEGIN
  SELECT string_agg(pc.relname, ', ' ORDER BY pc.relname)
    INTO unprotected
  FROM pg_class pc
  JOIN pg_namespace pn ON pn.oid = pc.relnamespace AND pn.nspname = 'public'
  WHERE pc.relname IN ('LedgerAccount', 'LedgerJournal', 'LedgerLine', 'FeeDiscount', 'FeeRefund', 'FeeCredit', 'GatewaySettlement', 'DocumentSequence', 'FeeInstalmentPlan', 'FeeInstalment', 'GatewaySettlementPayment', 'FeeCreditApplication')
    AND (NOT pc.relrowsecurity OR NOT pc.relforcerowsecurity
         OR NOT EXISTS (SELECT 1 FROM pg_policies p
                        WHERE p.schemaname = 'public' AND p.tablename = pc.relname
                          AND p.policyname = 'eduos_tenant_isolation'));

  IF unprotected IS NOT NULL THEN
    RAISE EXCEPTION 'RLS still missing on: %', unprotected;
  END IF;
END $$;


-- ── Database invariants ────────────────────────────────────────────────────

-- 1. A journal's legs sum to zero. Deferred, so it is checked at COMMIT: the
--    service may insert legs in several statements. `imbalance` is bigint and
--    "LedgerLine"."amount" is BIGINT from the start (an INT4 leg overflows at
--    NGN 21,474,836.47).
CREATE OR REPLACE FUNCTION eduos_ledger_journal_balanced()
RETURNS trigger
LANGUAGE plpgsql
AS $fn$
DECLARE
  target_journal text := COALESCE(NEW."journalId", OLD."journalId");
  imbalance bigint;
  remaining bigint;
BEGIN
  SELECT COALESCE(SUM("amount"), 0), COUNT(*) INTO imbalance, remaining
  FROM public."LedgerLine" WHERE "journalId" = target_journal;

  IF imbalance <> 0 THEN
    RAISE EXCEPTION 'ledger journal % is unbalanced by % kobo (debits must equal credits)', target_journal, imbalance;
  END IF;

  IF remaining = 0 THEN
    RAISE EXCEPTION 'ledger journal % has no legs - a journal must post at least a debit and a credit', target_journal;
  END IF;

  RETURN NULL;
END;
$fn$;

CREATE CONSTRAINT TRIGGER "LedgerLine_balanced"
AFTER INSERT ON "LedgerLine"
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW EXECUTE FUNCTION eduos_ledger_journal_balanced();

-- 2. Posted ledger rows and the two append-only link tables are facts: they
--    are corrected by a counter-entry, never edited or removed. Reuses the
--    function FeePayment's own trigger calls (20261026180000).
CREATE TRIGGER "LedgerJournal_immutable" BEFORE UPDATE OR DELETE ON "LedgerJournal"
FOR EACH ROW EXECUTE FUNCTION reject_financial_ledger_mutation();
CREATE TRIGGER "LedgerLine_immutable" BEFORE UPDATE OR DELETE ON "LedgerLine"
FOR EACH ROW EXECUTE FUNCTION reject_financial_ledger_mutation();
CREATE TRIGGER "GatewaySettlementPayment_immutable" BEFORE UPDATE OR DELETE ON "GatewaySettlementPayment"
FOR EACH ROW EXECUTE FUNCTION reject_financial_ledger_mutation();
CREATE TRIGGER "FeeCreditApplication_immutable" BEFORE UPDATE OR DELETE ON "FeeCreditApplication"
FOR EACH ROW EXECUTE FUNCTION reject_financial_ledger_mutation();

-- 3. FeePaymentCorrection is no longer one-per-payment (partial provider
--    reversals need several). The rule that replaces the unique index:
--      - a correction belongs to the payment's own school and invoice;
--      - it reduces the payment (amountDelta < 0);
--      - all corrections together never exceed the payment amount;
--      - a VOID is the whole payment, and nothing follows or precedes it.
--    The payment row is locked FOR UPDATE (a row lock; it does not fire the
--    FeePayment UPDATE trigger) so two concurrent corrections serialise.
CREATE OR REPLACE FUNCTION eduos_fee_payment_correction_guard()
RETURNS trigger
LANGUAGE plpgsql
AS $fn$
DECLARE
  pay RECORD;
  already bigint;
  has_void boolean;
BEGIN
  SELECT "amount", "schoolId", "invoiceId" INTO pay
  FROM public."FeePayment" WHERE "id" = NEW."paymentId" FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'payment correction refers to a payment that does not exist';
  END IF;
  IF pay."schoolId" <> NEW."schoolId" OR pay."invoiceId" <> NEW."invoiceId" THEN
    RAISE EXCEPTION 'payment correction must belong to the payment''s own school and invoice';
  END IF;
  IF NEW."amountDelta" >= 0 THEN
    RAISE EXCEPTION 'payment correction must reduce the payment (amountDelta < 0)';
  END IF;

  SELECT COALESCE(SUM("amountDelta"), 0), COALESCE(bool_or("action" = 'VOID'), false)
    INTO already, has_void
  FROM public."FeePaymentCorrection" WHERE "paymentId" = NEW."paymentId";

  IF has_void THEN
    RAISE EXCEPTION 'payment % is already voided', NEW."paymentId";
  END IF;
  IF NEW."action" = 'VOID' AND (already <> 0 OR NEW."amountDelta" <> -pay."amount") THEN
    RAISE EXCEPTION 'a void must reverse the whole of an uncorrected payment';
  END IF;
  IF pay."amount" + already + NEW."amountDelta" < 0 THEN
    RAISE EXCEPTION 'corrections on payment % would exceed the amount paid', NEW."paymentId";
  END IF;

  RETURN NEW;
END;
$fn$;

CREATE TRIGGER "FeePaymentCorrection_guard" BEFORE INSERT ON "FeePaymentCorrection"
FOR EACH ROW EXECUTE FUNCTION eduos_fee_payment_correction_guard();

-- 4. Money documents cannot be negative or over-applied.
ALTER TABLE "FeeDiscount" ADD CONSTRAINT "FeeDiscount_amount_positive" CHECK ("amountNaira" > 0);
ALTER TABLE "FeeRefund" ADD CONSTRAINT "FeeRefund_amount_positive" CHECK ("amountNaira" > 0);
ALTER TABLE "FeeCredit" ADD CONSTRAINT "FeeCredit_amounts_valid"
  CHECK ("amountNaira" > 0 AND "amountRemainingNaira" >= 0 AND "amountRemainingNaira" <= "amountNaira");
ALTER TABLE "FeeCreditApplication" ADD CONSTRAINT "FeeCreditApplication_amount_positive" CHECK ("amountNaira" > 0);
ALTER TABLE "FeeInstalment" ADD CONSTRAINT "FeeInstalment_amount_positive" CHECK ("amountNaira" > 0);
ALTER TABLE "GatewaySettlementPayment" ADD CONSTRAINT "GatewaySettlementPayment_amount_positive" CHECK ("amountKobo" > 0);
ALTER TABLE "GatewaySettlement" ADD CONSTRAINT "GatewaySettlement_amounts_valid"
  CHECK ("grossKobo" >= 0 AND "chargesKobo" >= 0 AND "netKobo" >= 0 AND "matchedKobo" >= 0);
ALTER TABLE "LedgerLine" ADD CONSTRAINT "LedgerLine_amount_nonzero" CHECK ("amount" <> 0);
ALTER TABLE "DocumentSequence" ADD CONSTRAINT "DocumentSequence_next_positive" CHECK ("nextValue" >= 1);

-- 5. At most one ACTIVE instalment plan per invoice (check-then-insert in the
--    service races). Partial index: Prisma's schema language cannot express
--    it, so it lives here only.
CREATE UNIQUE INDEX "FeeInstalmentPlan_one_active_per_invoice"
ON "FeeInstalmentPlan"("invoiceId")
WHERE "status" = 'ACTIVE';
