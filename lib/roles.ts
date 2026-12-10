/**
 * Role vocabulary, role GROUPS, in-school inheritance and role rank.
 *
 * Ported from Famex OS and adapted for a multi-school platform.
 *
 * The rule: **name the group, never re-derive it.** A route that needs
 * "finance" imports FINANCE_ROLES; adding a role is a one-line change here
 * plus the enum migration.
 *
 * Deliberately prisma-free (string union + plain arrays) so client components
 * and the EDGE middleware can import it. tests/lib/roles.test.ts asserts the
 * union and the Prisma `UserRole` enum stay exactly in step.
 *
 * ── SUPER_ADMIN is a PLATFORM role, not a school role ──────────────────────
 * In Famex (one school per install) a super admin inherited ADMIN and
 * DIRECTOR. Here SUPER_ADMIN is the platform operator, and the `schoolId` on
 * their session is whichever school their user row happens to sit in.
 * Inheriting school roles would make them an administrator of that arbitrary
 * school on every route. So SUPER_ADMIN matches ONLY where a route names
 * SUPER_ADMIN explicitly (as EduPortal's routes already do where intended).
 */

export type Role =
  | "SUPER_ADMIN"
  | "ADMIN"
  | "DIRECTOR"
  | "BURSAR"
  | "COORDINATOR"
  | "HOD"
  | "TEACHER"
  | "PARENT"
  | "STUDENT"
  | "IT_STUDENT"
  | "PROPRIETOR"
  | "PRINCIPAL"
  | "VICE_PRINCIPAL"
  | "LIBRARIAN"
  | "NURSE";

export const ALL_ROLES: readonly Role[] = [
  "SUPER_ADMIN",
  "ADMIN",
  "DIRECTOR",
  "BURSAR",
  "COORDINATOR",
  "HOD",
  "TEACHER",
  "PARENT",
  "STUDENT",
  "IT_STUDENT",
  "PROPRIETOR",
  "PRINCIPAL",
  "VICE_PRINCIPAL",
  "LIBRARIAN",
  "NURSE",
];

/** Human label for staff screens — the enum is never shown raw to a user. */
export const ROLE_LABELS: Record<Role, string> = {
  SUPER_ADMIN: "Platform Administrator",
  ADMIN: "Administrator",
  DIRECTOR: "Director",
  PROPRIETOR: "Proprietor",
  PRINCIPAL: "Principal",
  VICE_PRINCIPAL: "Vice Principal",
  BURSAR: "Bursar",
  COORDINATOR: "Coordinator",
  HOD: "Head of Department",
  TEACHER: "Teacher",
  LIBRARIAN: "Librarian",
  NURSE: "School Nurse",
  PARENT: "Parent",
  STUDENT: "Student",
  IT_STUDENT: "IT Academy Student",
};

/**
 * School leadership: may approve money movements (approver ≠ requester is
 * still enforced in the service), decide result corrections, and administer
 * the school.
 */
export const LEADERSHIP_ROLES: readonly Role[] = ["ADMIN", "DIRECTOR", "PROPRIETOR", "PRINCIPAL"];

/** Roles that work inside the admin workspace. */
export const ADMIN_WORKSPACE_ROLES: readonly Role[] = [
  "ADMIN",
  "DIRECTOR",
  "PROPRIETOR",
  "PRINCIPAL",
  "VICE_PRINCIPAL",
  "BURSAR",
  "COORDINATOR",
];

/**
 * Finance team: fees, finances and the bursar queues. Every finance route
 * passes this (or FINANCE_APPROVER_ROLES) to requireModule EXPLICITLY — the
 * guard has no default role list, so a money route cannot inherit the wider
 * admin workspace by omission.
 */
export const FINANCE_ROLES: readonly Role[] = [
  "ADMIN",
  "DIRECTOR",
  "PROPRIETOR",
  "PRINCIPAL",
  "BURSAR",
  "COORDINATOR",
];

/** Approves discounts/refunds/adjustments. Requesting is wider; approving is leadership only. */
export const FINANCE_APPROVER_ROLES: readonly Role[] = LEADERSHIP_ROLES;

/** Academic oversight: gradebook lock/release and result-correction decisions. */
export const ACADEMIC_ADMIN_ROLES: readonly Role[] = [
  "ADMIN",
  "DIRECTOR",
  "PRINCIPAL",
  "VICE_PRINCIPAL",
  "COORDINATOR",
];

/** Operations modules (library / clinic / inventory) day-to-day operators. */
export const OPERATIONS_ROLES: readonly Role[] = [
  "ADMIN",
  "DIRECTOR",
  "PRINCIPAL",
  "LIBRARIAN",
  "NURSE",
];

/** Library arm: the librarian runs it; leadership and teaching staff use it. */
export const LIBRARY_ROLES: readonly Role[] = [
  "ADMIN",
  "DIRECTOR",
  "PROPRIETOR",
  "PRINCIPAL",
  "VICE_PRINCIPAL",
  "COORDINATOR",
  "HOD",
  "TEACHER",
  "LIBRARIAN",
];

/**
 * Clinic / health arm. CHILD HEALTH DATA is need-to-know, so this list is
 * deliberately narrower than LIBRARY_ROLES: the nurse runs the arm, academic
 * leadership oversees it, and the proprietor (a non-academic owner), the
 * bursar and the librarian are out. ClinicVisit / MedicalAlert rows must only
 * ever be read through a route guarded with this list AND scoped by schoolId.
 */
export const CLINIC_ROLES: readonly Role[] = [
  "ADMIN",
  "DIRECTOR",
  "PRINCIPAL",
  "VICE_PRINCIPAL",
  "COORDINATOR",
  "TEACHER",
  "NURSE",
];

/** Inventory & assets arm: the bursar tracks assets alongside money. */
export const INVENTORY_ROLES: readonly Role[] = ["ADMIN", "DIRECTOR", "BURSAR"];

/** People administration (Staff & HR): who may create, invite and edit staff accounts. */
export const PEOPLE_ADMIN_ROLE_NAMES: readonly Role[] = ["ADMIN", "DIRECTOR", "COORDINATOR"];

/**
 * Roles the staff provisioning flow may create. PARENT / STUDENT / IT_STUDENT
 * are excluded on purpose (students come from enrolment, parents from linkage
 * to a student, IT students from the IT academy sign-up), and SUPER_ADMIN is
 * never created from inside a school. WHICH of these a given actor may create
 * is a second, separate question: see canProvisionRole().
 */
export const PROVISIONABLE_STAFF_ROLES: readonly Role[] = ALL_ROLES.filter(
  (role) =>
    role !== "SUPER_ADMIN" && role !== "PARENT" && role !== "STUDENT" && role !== "IT_STUDENT",
);

/**
 * Roles that are EXPECTED to enrol a second factor: anyone who can move money
 * or administer accounts. This drives a prompt on the security settings page —
 * nothing more. MFA is opt-in for every role (there is no required list): on
 * the day this ships no account has a second factor, so requiring one would
 * lock every platform and school administrator out. Once an account HAS
 * enrolled, the second factor is enforced on every sign-in and every request
 * (lib/session.ts).
 */
export const MFA_EXPECTED_ROLES: readonly Role[] = [
  "SUPER_ADMIN",
  "ADMIN",
  "DIRECTOR",
  "PROPRIETOR",
  "PRINCIPAL",
  "BURSAR",
];

/**
 * In-school inheritance.
 *
 *   • DIRECTOR ⊇ ADMIN — wherever a route admits ADMIN, the school's director
 *     is admitted too.
 *   • SUPER_ADMIN inherits NOTHING. It matches only when named.
 *
 * Kept this small on purpose: every other relationship is expressed by naming
 * a group above, which is readable at the call site.
 */
export function roleMatches(role: string, allowed: readonly string[]): boolean {
  if (allowed.includes(role)) return true;
  if (role === "SUPER_ADMIN") return false;
  return role === "DIRECTOR" && allowed.includes("ADMIN");
}

export function isRole(value: string): value is Role {
  return (ALL_ROLES as readonly string[]).includes(value);
}

export function roleIn(role: Role | string, group: readonly Role[]): boolean {
  return roleMatches(role, group);
}

/**
 * Role rank — who may CREATE (or promote someone to) which role.
 *
 * Before this, the staff screens checked only "is the actor a people admin"
 * and then accepted any staff role from the request body, so a COORDINATOR
 * could mint an ADMIN or a DIRECTOR and an ADMIN could mint a DIRECTOR: a
 * one-request privilege escalation.
 *
 * The rule is strict: the creator must OUTRANK the role being granted. Equal
 * rank is refused, so an administrator cannot clone themselves; a peer is
 * created by someone above (the director/proprietor, or the platform).
 *
 * Roles that share a number are peers (neither can create the other).
 */
export const ROLE_RANK: Record<Role, number> = {
  SUPER_ADMIN: 100,
  PROPRIETOR: 90,
  DIRECTOR: 85,
  ADMIN: 80,
  PRINCIPAL: 70,
  VICE_PRINCIPAL: 60,
  COORDINATOR: 50,
  BURSAR: 50,
  HOD: 40,
  TEACHER: 30,
  LIBRARIAN: 30,
  NURSE: 30,
  PARENT: 10,
  STUDENT: 5,
  IT_STUDENT: 5,
};

/** Rank of a role; an unknown string ranks below everything. */
export function roleRank(role: Role | string): number {
  return isRole(role) ? ROLE_RANK[role] : 0;
}

/** True when `actor` strictly outranks `target`. Unknown roles never outrank and are never grantable. */
export function outranks(actor: Role | string, target: Role | string): boolean {
  if (!isRole(actor) || !isRole(target)) return false;
  return ROLE_RANK[actor] > ROLE_RANK[target];
}

/**
 * May `actor` create an account with (or change an account to) `target`?
 *
 * Strictly-outranks, plus two fixed rules: SUPER_ADMIN is never granted by
 * this check (the platform console has its own, separate path), and nothing
 * unknown is grantable.
 */
export function canProvisionRole(actor: Role | string, target: Role | string): boolean {
  if (target === "SUPER_ADMIN") return false;
  return outranks(actor, target);
}

/** The subset of `candidates` that `actor` may create — for populating a role picker. */
export function provisionableRolesFor(
  actor: Role | string,
  candidates: readonly Role[] = PROVISIONABLE_STAFF_ROLES,
): Role[] {
  return candidates.filter((role) => canProvisionRole(actor, role));
}

/**
 * May `actor` modify (suspend, reset, re-role, delete) an account that
 * currently holds `targetCurrentRole`? Same strict rule: you cannot act on a
 * peer or a superior.
 */
export function canManageAccountWithRole(
  actor: Role | string,
  targetCurrentRole: Role | string,
): boolean {
  return outranks(actor, targetCurrentRole);
}
