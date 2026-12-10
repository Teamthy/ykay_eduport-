import { NextResponse } from "next/server";
import { getSession } from "@/lib/session";
export async function GET() {
  // Readable while a password change is pending: the change-password screen
  // (web and mobile) uses it to learn who is signed in and that the change is
  // still owed (`user.mustChangePassword`, read from the database).
  const user = await getSession({ allowPendingPasswordChange: true });
  return user ? NextResponse.json({ user }) : NextResponse.json({ user: null }, { status: 401 });
}
