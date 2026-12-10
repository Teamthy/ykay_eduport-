/**
 * Prisma-free module catalogue, safe to import from client components.
 *
 * ENFORCED_MODULES lists the modules whose API routes call moduleGate(); only
 * these can be switched off from the platform console. Others (attendance,
 * notifications, it_education) are not yet gated, so offering a switch for
 * them would claim an effect that does not exist.
 */
export const ENFORCED_MODULES = [
  "admissions",
  "fees",
  "expenses",
  "budgets",
  "gradebook",
  "exams",
  "report_cards",
  "news",
  "staff_attendance",
] as const;

export type EnforcedModuleKey = (typeof ENFORCED_MODULES)[number];

export const MODULE_LABELS = {
  admissions: "Admissions",
  attendance: "Attendance",
  fees: "Fees",
  gradebook: "Gradebook",
  exams: "Exams & CBT",
  report_cards: "Report cards",
  news: "News",
  staff_attendance: "Staff attendance",
  notifications: "Notifications",
  expenses: "Expenses",
  budgets: "Budgets",
  it_education: "IT education",
} as const;
