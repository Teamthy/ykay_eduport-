/**
 * The role × workspace entitlement matrix — one source of truth for WHERE
 * each role may go in the browser.
 *
 * middleware.ts and the login page READ this table; nobody re-derives a role
 * list for a destination or a prefix. API authority stays in each route
 * (`requireRole` / `requireModule(module, GROUP)` with the groups in
 * lib/roles.ts).
 *
 * Ported from Famex OS with three deliberate differences:
 *   • IT_STUDENT and the `it-portal` workspace exist here.
 *   • For the ten roles EduPortal already had, every row reproduces the
 *     hand-written table that used to live in middleware.ts EXACTLY (asserted
 *     by tests/lib/rbac-entitlements.test.ts), so this file changes no
 *     existing user's reach.
 *   • SUPER_ADMIN is the platform operator: `/super-admin`, plus the `/admin`
 *     pages it could already open. It gets no teacher/staff workspace.
 *
 * Prisma-free and next/headers-free so the EDGE middleware can import it.
 */
import { ALL_ROLES, type Role } from "@/lib/roles";

/** The protected top-level workspaces (mirrors middleware's prefixes). */
export type PortalArea =
  | "admin"
  | "admin-admissions"
  | "teacher"
  | "parent"
  | "student"
  | "staff"
  | "it-portal"
  | "super-admin";

export const PORTAL_AREAS: readonly PortalArea[] = [
  "super-admin",
  "admin",
  "admin-admissions",
  "teacher",
  "parent",
  "student",
  "staff",
  "it-portal",
];

export type RoleEntitlement = {
  /**
   * Where login lands this role AND where middleware bounces it when it
   * wanders into a workspace that is not theirs. `home` must sit inside one
   * of the role's own `areas` or the bounce becomes a loop — the test suite
   * asserts exactly that.
   */
  home: string;
  /** Protected workspaces this role may enter (middleware-enforced). */
  areas: readonly PortalArea[];
  /** Whether the grouped admin sidebar renders for this role at all. */
  adminNav: boolean;
};

export const ROLE_ENTITLEMENTS: Record<Role, RoleEntitlement> = {
  SUPER_ADMIN: {
    home: "/super-admin",
    areas: ["super-admin", "admin", "admin-admissions"],
    adminNav: true,
  },
  ADMIN: {
    home: "/admin",
    areas: ["admin", "admin-admissions", "teacher", "staff", "it-portal"],
    adminNav: true,
  },
  DIRECTOR: {
    home: "/admin",
    areas: ["admin", "admin-admissions", "teacher", "staff", "it-portal"],
    adminNav: true,
  },
  COORDINATOR: {
    home: "/admin",
    areas: ["admin", "admin-admissions", "staff"],
    adminNav: true,
  },
  BURSAR: {
    home: "/admin",
    areas: ["admin", "admin-admissions", "staff"],
    adminNav: true,
  },
  // ── New with the Famex port ──
  // PROPRIETOR: owner oversight, not classroom presence.
  PROPRIETOR: {
    home: "/admin",
    areas: ["admin", "admin-admissions", "staff"],
    adminNav: true,
  },
  // Academic leadership observes classes, so it gets the teacher workspace.
  PRINCIPAL: {
    home: "/admin",
    areas: ["admin", "admin-admissions", "teacher", "staff"],
    adminNav: true,
  },
  VICE_PRINCIPAL: {
    home: "/admin",
    areas: ["admin", "admin-admissions", "teacher", "staff"],
    adminNav: true,
  },
  // Their arms live under /admin; what they can DO there is the API's call
  // (LIBRARY_ROLES / CLINIC_ROLES).
  LIBRARIAN: {
    home: "/admin/library",
    areas: ["admin"],
    adminNav: true,
  },
  NURSE: {
    home: "/admin/clinic",
    areas: ["admin"],
    adminNav: true,
  },
  HOD: {
    home: "/teacher/dashboard",
    areas: ["teacher", "staff"],
    adminNav: false,
  },
  TEACHER: {
    home: "/teacher/dashboard",
    areas: ["teacher", "staff"],
    adminNav: false,
  },
  PARENT: {
    home: "/parent/dashboard",
    areas: ["parent"],
    adminNav: false,
  },
  STUDENT: {
    home: "/student/dashboard",
    areas: ["student", "it-portal"],
    adminNav: false,
  },
  IT_STUDENT: {
    home: "/it-portal/dashboard",
    areas: ["it-portal"],
    adminNav: false,
  },
};

/** Every role the matrix knows — tests assert this equals ALL_ROLES. */
export const ENTITLED_ROLES: readonly Role[] = ALL_ROLES;

/** Where login lands a role, and where middleware bounces it. */
export function homeFor(role: Role | string): string {
  const entitlement = ROLE_ENTITLEMENTS[role as Role];
  // Unknown/garbage role strings (a stale JWT, a hand-edited cookie) get the
  // least privileged workspace rather than an exception in the edge runtime.
  return entitlement ? entitlement.home : "/student/dashboard";
}

/** Does this role's entitlement include the given workspace? */
export function canEnterArea(role: Role | string, area: PortalArea): boolean {
  const entitlement = ROLE_ENTITLEMENTS[role as Role];
  return entitlement ? entitlement.areas.includes(area) : false;
}

/**
 * Which protected workspace a pathname belongs to, or null when it is not
 * one. Segment-exact on purpose: `"/admin-admissions/x"` is NOT `/admin`.
 */
export function areaOfPath(pathname: string): PortalArea | null {
  const first = pathname.split("/")[1];
  return (PORTAL_AREAS as readonly string[]).includes(first ?? "") ? (first as PortalArea) : null;
}

/**
 * Middleware's page-level question: may this role open this pathname?
 * `/change-password` and `/settings` are handled by the caller (every
 * signed-in role may).
 */
export function canRoleEnterPath(role: Role | string, pathname: string): boolean {
  const area = areaOfPath(pathname);
  if (area === null) return false;
  return canEnterArea(role, area);
}

/** Roles for which the grouped admin sidebar renders at all. */
export const ADMIN_NAV_ROLES: readonly Role[] = ALL_ROLES.filter(
  (role) => ROLE_ENTITLEMENTS[role].adminNav,
);
