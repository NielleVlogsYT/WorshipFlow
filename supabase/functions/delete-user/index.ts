import { createClient } from "npm:@supabase/supabase-js@2";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, apikey, x-client-info, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

function response(body: Record<string, unknown>, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });
}

Deno.serve(async (request) => {
  if (request.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }
  if (request.method !== "POST") return response({ message: "Method not allowed." }, 405);

  try {
    const supabaseUrl = Deno.env.get("SUPABASE_URL");
    const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
    const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
    if (!supabaseUrl || !anonKey || !serviceRoleKey) {
      throw new Error("Supabase function environment is not configured.");
    }

    const authorization = request.headers.get("authorization");
    if (!authorization?.startsWith("Bearer ")) return response({ message: "Unauthorized." }, 401);
    const accessToken = authorization.slice("Bearer ".length);
    const userClient = createClient(supabaseUrl, anonKey, {
      global: { headers: { Authorization: authorization } },
      auth: { persistSession: false, autoRefreshToken: false },
    });
    const { data: userData, error: userError } = await userClient.auth.getUser(accessToken);
    if (userError || !userData.user) return response({ message: "Unauthorized." }, 401);

    const { data: isAdmin, error: adminError } = await userClient.rpc("is_admin");
    if (adminError) throw adminError;
    if (!isAdmin) return response({ message: "Only administrators can delete users." }, 403);

    const body = await request.json();
    if (typeof body?.user_id !== "string" || !body.user_id) {
      return response({ message: "A user ID is required." }, 400);
    }
    if (body.user_id === userData.user.id) {
      return response({ message: "You cannot delete your own account." }, 400);
    }

    const admin = createClient(supabaseUrl, serviceRoleKey, {
      auth: { persistSession: false, autoRefreshToken: false },
    });
    const { data: profile, error: profileError } = await admin
      .from("profiles")
      .select("id,musician_id")
      .eq("id", body.user_id)
      .maybeSingle();
    if (profileError) throw profileError;
    if (!profile) return response({ message: "User account not found." }, 404);

    if (profile.musician_id) {
      const { data: otherProfiles, error: linkedProfilesError } = await admin
        .from("profiles")
        .select("id")
        .eq("musician_id", profile.musician_id)
        .neq("id", profile.id);
      if (linkedProfilesError) throw linkedProfilesError;
      if (otherProfiles?.length) {
        return response({ message: "This musician is linked to other accounts. Resolve the account links before deleting this user." }, 409);
      }
    }

    const { error: accountError } = await admin.auth.admin.deleteUser(profile.id);
    if (accountError) throw new Error(`The login account could not be deleted: ${accountError.message}`);

    if (profile.musician_id) {
      const { error: assignmentsError } = await admin
        .from("schedule_assignments")
        .delete()
        .eq("musician_id", profile.musician_id);
      if (assignmentsError) {
        return response({ message: `The login account was deleted, but the musician's lineup assignments could not be removed: ${assignmentsError.message}` }, 500);
      }

      const { error: musicianError } = await admin
        .from("musicians")
        .delete()
        .eq("id", profile.musician_id);
      if (musicianError) {
        return response({ message: `The login account was deleted and lineup assignments were removed, but the linked musician could not be deleted: ${musicianError.message}` }, 500);
      }
    }

    return response({
      message: profile.musician_id
        ? "User account, linked musician, and lineup assignments deleted. Schedules were kept."
        : "User account deleted.",
    });
  } catch (error) {
    console.error("Delete user request failed:", error);
    return response({
      message: error instanceof Error ? error.message : "User deletion failed.",
    }, 500);
  }
});
