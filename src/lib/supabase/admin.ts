import "server-only";
import { createClient as createSupabaseClient } from "@supabase/supabase-js";

// Client com service_role — so pode ser usado em codigo que roda no servidor
// (Server Actions, Route Handlers). Nunca importar isso em um Client Component.
// Necessario pra convidar usuarios (auth.admin.inviteUserByEmail), que exige
// privilegio de admin e nao existe no client normal baseado em sessao/cookies.
// `url` opcional: a rota de liberação do marketplace passa a URL que acabou de
// validar contra o Staging; os demais chamadores seguem com a do ambiente.
export function createAdminClient(url: string = process.env.NEXT_PUBLIC_SUPABASE_URL!) {
  return createSupabaseClient(url, process.env.SUPABASE_SERVICE_ROLE_KEY!, {
    auth: { autoRefreshToken: false, persistSession: false },
  });
}
