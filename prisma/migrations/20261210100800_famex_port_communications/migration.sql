-- Famex port (Batch 0), 9/9: targeted publications, message templates,
-- communication consent, delivery receipts and cost on notification jobs, and
-- the WhatsApp inbound log.
--
-- "NewsPost"."audience" defaults to PUBLIC, so every existing post stays
-- exactly as visible as it is today. A non-PUBLIC post must never be returned
-- by the public /api/news route (that filter is the communications batch's).
--
-- Online safety:
--   - ADD COLUMN on "NewsPost" / "NotificationJob": constant default or
--     nullable, catalog-only.
--   - Three CREATE INDEX statements on existing tables ("NewsPost",
--     "NotificationJob" x2) are non-concurrent and block writes to that table
--     while they build. "NotificationJob" is the large one (the dispatcher
--     queue): the notification worker pauses for the build, then continues.
--   - Two foreign keys are added on new, all-NULL columns
--     ("NewsPost"."targetClassId", "NotificationJob"."recipientUserId"); the
--     validation scan finds nothing to check.
--   - No data is changed.
--
-- Forward-only. Rollback: drop the four tables, the added columns and indexes,
-- and the two enums.

-- Enums
CREATE TYPE "WhatsAppInboundStatus" AS ENUM ('RECEIVED', 'PROCESSING', 'PROCESSED', 'IGNORED', 'FAILED');

CREATE TYPE "NewsAudience" AS ENUM ('PUBLIC', 'ALL_PARENTS', 'CLASS_PARENTS', 'SELECTED_PARENTS');

-- Existing tables: additive columns (constant defaults only, so no table rewrite)
ALTER TABLE "NewsPost" ADD COLUMN     "audience" "NewsAudience" NOT NULL DEFAULT 'PUBLIC',
ADD COLUMN     "targetClassId" TEXT;

ALTER TABLE "NotificationJob" ADD COLUMN     "costKobo" INTEGER,
ADD COLUMN     "deliveredAt" TIMESTAMP(3),
ADD COLUMN     "providerMessageId" TEXT,
ADD COLUMN     "recipientUserId" TEXT,
ADD COLUMN     "templateKey" TEXT;

-- New tables
CREATE TABLE "NewsPostRecipient" (
    "id" TEXT NOT NULL,
    "schoolId" TEXT NOT NULL,
    "newsPostId" TEXT NOT NULL,
    "parentProfileId" TEXT NOT NULL,
    "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,

    CONSTRAINT "NewsPostRecipient_pkey" PRIMARY KEY ("id")
);

CREATE TABLE "MessageTemplate" (
    "id" TEXT NOT NULL,
    "schoolId" TEXT NOT NULL,
    "key" TEXT NOT NULL,
    "kind" "NotificationKind" NOT NULL,
    "channel" "AlertChannel" NOT NULL,
    "subject" TEXT NOT NULL,
    "body" TEXT NOT NULL,
    "variables" JSONB,
    "version" INTEGER NOT NULL DEFAULT 1,
    "isActive" BOOLEAN NOT NULL DEFAULT true,
    "createdByUserId" TEXT,
    "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
    "updatedAt" TIMESTAMP(3) NOT NULL,

    CONSTRAINT "MessageTemplate_pkey" PRIMARY KEY ("id")
);

CREATE TABLE "CommunicationConsent" (
    "id" TEXT NOT NULL,
    "schoolId" TEXT NOT NULL,
    "userId" TEXT NOT NULL,
    "channel" "AlertChannel" NOT NULL,
    "kind" "NotificationKind" NOT NULL,
    "optedIn" BOOLEAN NOT NULL DEFAULT true,
    "source" TEXT NOT NULL DEFAULT 'portal',
    "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
    "updatedAt" TIMESTAMP(3) NOT NULL,

    CONSTRAINT "CommunicationConsent_pkey" PRIMARY KEY ("id")
);

CREATE TABLE "WhatsAppInboundMessage" (
    "id" TEXT NOT NULL,
    "schoolId" TEXT NOT NULL,
    "parentProfileId" TEXT,
    "providerMessageId" TEXT NOT NULL,
    "status" "WhatsAppInboundStatus" NOT NULL DEFAULT 'RECEIVED',
    "processingToken" TEXT,
    "replyText" TEXT,
    "replyAcceptedAt" TIMESTAMP(3),
    "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
    "updatedAt" TIMESTAMP(3) NOT NULL,

    CONSTRAINT "WhatsAppInboundMessage_pkey" PRIMARY KEY ("id")
);

-- Indexes
CREATE INDEX "NewsPostRecipient_schoolId_parentProfileId_createdAt_idx" ON "NewsPostRecipient"("schoolId", "parentProfileId", "createdAt");

CREATE UNIQUE INDEX "NewsPostRecipient_newsPostId_parentProfileId_key" ON "NewsPostRecipient"("newsPostId", "parentProfileId");

CREATE INDEX "MessageTemplate_schoolId_kind_idx" ON "MessageTemplate"("schoolId", "kind");

CREATE UNIQUE INDEX "MessageTemplate_schoolId_key_channel_key" ON "MessageTemplate"("schoolId", "key", "channel");

CREATE INDEX "CommunicationConsent_schoolId_channel_kind_idx" ON "CommunicationConsent"("schoolId", "channel", "kind");

CREATE UNIQUE INDEX "CommunicationConsent_userId_channel_kind_key" ON "CommunicationConsent"("userId", "channel", "kind");

CREATE UNIQUE INDEX "WhatsAppInboundMessage_providerMessageId_key" ON "WhatsAppInboundMessage"("providerMessageId");

CREATE INDEX "WhatsAppInboundMessage_schoolId_status_createdAt_idx" ON "WhatsAppInboundMessage"("schoolId", "status", "createdAt");

CREATE INDEX "WhatsAppInboundMessage_parentProfileId_createdAt_idx" ON "WhatsAppInboundMessage"("parentProfileId", "createdAt");

CREATE INDEX "NewsPost_schoolId_audience_targetClassId_idx" ON "NewsPost"("schoolId", "audience", "targetClassId");

CREATE INDEX "NotificationJob_providerMessageId_idx" ON "NotificationJob"("providerMessageId");

CREATE INDEX "NotificationJob_recipientUserId_idx" ON "NotificationJob"("recipientUserId");

-- Foreign keys
ALTER TABLE "NotificationJob" ADD CONSTRAINT "NotificationJob_recipientUserId_fkey" FOREIGN KEY ("recipientUserId") REFERENCES "User"("id") ON DELETE SET NULL ON UPDATE CASCADE;

ALTER TABLE "NewsPost" ADD CONSTRAINT "NewsPost_targetClassId_fkey" FOREIGN KEY ("targetClassId") REFERENCES "SchoolClass"("id") ON DELETE SET NULL ON UPDATE CASCADE;

ALTER TABLE "NewsPostRecipient" ADD CONSTRAINT "NewsPostRecipient_schoolId_fkey" FOREIGN KEY ("schoolId") REFERENCES "School"("id") ON DELETE CASCADE ON UPDATE CASCADE;

ALTER TABLE "NewsPostRecipient" ADD CONSTRAINT "NewsPostRecipient_newsPostId_fkey" FOREIGN KEY ("newsPostId") REFERENCES "NewsPost"("id") ON DELETE CASCADE ON UPDATE CASCADE;

ALTER TABLE "NewsPostRecipient" ADD CONSTRAINT "NewsPostRecipient_parentProfileId_fkey" FOREIGN KEY ("parentProfileId") REFERENCES "ParentProfile"("id") ON DELETE CASCADE ON UPDATE CASCADE;

ALTER TABLE "MessageTemplate" ADD CONSTRAINT "MessageTemplate_schoolId_fkey" FOREIGN KEY ("schoolId") REFERENCES "School"("id") ON DELETE CASCADE ON UPDATE CASCADE;

ALTER TABLE "CommunicationConsent" ADD CONSTRAINT "CommunicationConsent_schoolId_fkey" FOREIGN KEY ("schoolId") REFERENCES "School"("id") ON DELETE CASCADE ON UPDATE CASCADE;

ALTER TABLE "CommunicationConsent" ADD CONSTRAINT "CommunicationConsent_userId_fkey" FOREIGN KEY ("userId") REFERENCES "User"("id") ON DELETE CASCADE ON UPDATE CASCADE;

ALTER TABLE "WhatsAppInboundMessage" ADD CONSTRAINT "WhatsAppInboundMessage_schoolId_fkey" FOREIGN KEY ("schoolId") REFERENCES "School"("id") ON DELETE CASCADE ON UPDATE CASCADE;

ALTER TABLE "WhatsAppInboundMessage" ADD CONSTRAINT "WhatsAppInboundMessage_parentProfileId_fkey" FOREIGN KEY ("parentProfileId") REFERENCES "ParentProfile"("id") ON DELETE SET NULL ON UPDATE CASCADE;

-- Tenant isolation: every new schoolId table gets the standard policies.
SELECT eduos_apply_tenant_rls('NewsPostRecipient');
SELECT eduos_apply_tenant_rls('MessageTemplate');
SELECT eduos_apply_tenant_rls('CommunicationConsent');
SELECT eduos_apply_tenant_rls('WhatsAppInboundMessage');

-- Prove it took, so a partially-applied migration fails here and not in CI.
DO $$
DECLARE
  unprotected text;
BEGIN
  SELECT string_agg(pc.relname, ', ' ORDER BY pc.relname)
    INTO unprotected
  FROM pg_class pc
  JOIN pg_namespace pn ON pn.oid = pc.relnamespace AND pn.nspname = 'public'
  WHERE pc.relname IN ('NewsPostRecipient', 'MessageTemplate', 'CommunicationConsent', 'WhatsAppInboundMessage')
    AND (NOT pc.relrowsecurity OR NOT pc.relforcerowsecurity
         OR NOT EXISTS (SELECT 1 FROM pg_policies p
                        WHERE p.schemaname = 'public' AND p.tablename = pc.relname
                          AND p.policyname = 'eduos_tenant_isolation'));

  IF unprotected IS NOT NULL THEN
    RAISE EXCEPTION 'RLS still missing on: %', unprotected;
  END IF;
END $$;

