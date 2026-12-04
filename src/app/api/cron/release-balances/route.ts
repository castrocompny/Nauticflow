import { NextResponse } from "next/server";
import { timingSafeEqual } from "crypto";
import { createAdminClient } from "@/lib/supabase/admin";
import { safeDbErrorCode } from "@/lib/safe-log-codes";
import { isConfirmedStagingSupabaseUrl } from "@/lib/staging-trial";

// Liberação de saldo bloqueado do marketplace (blocked -> available) em lote,
// usando as funções da migration 0098:
//   list_marketplace_releasable_reservations  -- candidatos, somente leitura
//   release_marketplace_reservation_balance   -- revalida TUDO sob as travas
//                                                antes de mover saldo
// A lista só indica candidatos: cada reserva é liberada por uma chamada
// própria (uma transação), e a função de liberação decide de verdade.
//
// NÃO está agendada (sem entrada em vercel.json) e fica DESLIGADA por padrão:
//   * Authorization: Bearer $CRON_SECRET obrigatório (mesmo mecanismo da rota
//     da agenda); ausente/errado -> 401, antes de qualquer outra coisa.
//   * Mesmo autenticada, só cria o cliente do banco com
//     MARKETPLACE_RELEASE_ENABLED exatamente "true".
//   * Trava de homologação: com a flag ligada, NEXT_PUBLIC_SUPABASE_URL tem de
//     ser exatamente a URL do Supabase Staging (com ou sem barra final);
//     ausente ou diferente -> 500 STAGING_GUARD_REJECTED antes de criar o
//     cliente ou ler a chave, sem o valor no log/resposta. A leitura é
//     dinâmica (o Next substitui process.env.NEXT_PUBLIC_* no build) e o
//     cliente é criado com essa mesma URL validada. Para operar em Production
//     esta trava precisa ser removida conscientemente.
//   * HEAD responde 405 (o Next ligaria HEAD ao GET, e GET move saldo).
//
// Limites por execução: páginas de 50, no máximo 200 reservas, prazo de 45 s
// (maxDuration 60). Cada chamada ao banco recebe um AbortSignal com o tempo
// restante. Chamada interrompida pelo prazo, ou resposta perdida no transporte
// (exceção ou erro sem código do banco/PostgREST), NÃO prova que a transação
// foi desfeita: o resultado é registrado como "indeterminate". O ledger fica
// correto de qualquer forma (se gravou, a próxima lista não traz a reserva; se
// não gravou, traz de novo e a liberação revalida), mas a contagem desta
// execução não é recuperada depois -- conferir pelo ledger.
//
// Falha de uma reserva é contada e registrada (só id da reserva e código
// seguro no log; só agregados na resposta) e não impede as demais: o cursor
// avança pelo último item da página, com o horário exatamente como veio do
// PostgREST. Nenhuma mensagem bruta do banco, segredo ou dado pessoal sai no
// log ou na resposta. Não chama o Asaas: a liberação só mexe no ledger.

export const dynamic = "force-dynamic";
export const maxDuration = 60;

const PAGE_SIZE = 50;
const MAX_ITEMS = 200;
const TIME_BUDGET_MS = 45_000;
const LIST_FN = "list_marketplace_releasable_reservations";
const RELEASE_FN = "release_marketplace_reservation_balance";

function safeEqual(a: string, b: string): boolean {
  const bufA = Buffer.from(a);
  const bufB = Buffer.from(b);
  if (bufA.length !== bufB.length) return false;
  return timingSafeEqual(bufA, bufB);
}

function isAuthorized(request: Request): boolean {
  const secret = process.env.CRON_SECRET;
  const header = request.headers.get("authorization");
  return Boolean(secret) && header !== null && safeEqual(header, `Bearer ${secret}`);
}

type Candidate = { reservationId: string; serviceAt: string };
type DbResult = { data?: unknown; error?: { code?: unknown; message?: unknown } | null };
type Outcome = { value?: DbResult; threw: boolean; aborted: boolean };

function parseCandidates(data: unknown): Candidate[] | null {
  if (!Array.isArray(data)) return null;
  const out: Candidate[] = [];
  for (const row of data) {
    const r = row as Record<string, unknown> | null;
    if (!r || typeof r.reservation_id !== "string" || typeof r.service_at_snapshot !== "string") return null;
    out.push({ reservationId: r.reservation_id, serviceAt: r.service_at_snapshot });
  }
  return out;
}

function parseRelease(data: unknown, reservationId: string): { cents: number; replay: boolean } | null {
  if (!Array.isArray(data) || data.length !== 1) return null;
  const r = data[0] as Record<string, unknown> | null;
  if (!r || r.reservation_id !== reservationId || typeof r.is_replay !== "boolean") return null;
  if (typeof r.released_cents !== "number" || !Number.isInteger(r.released_cents) || r.released_cents <= 0) return null;
  return { cents: r.released_cents, replay: r.is_replay };
}

// Executa uma chamada ao banco com o tempo que resta até o prazo.
async function untilDeadline(
  deadline: number,
  call: (signal: AbortSignal) => PromiseLike<DbResult>
): Promise<Outcome> {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), Math.max(0, deadline - performance.now()));
  try {
    const value = await call(controller.signal);
    return { value, threw: false, aborted: controller.signal.aborted };
  } catch {
    return { threw: true, aborted: controller.signal.aborted };
  } finally {
    clearTimeout(timer);
  }
}

export async function HEAD() {
  return new Response(null, { status: 405, headers: { allow: "GET" } });
}

export async function GET(request: Request) {
  if (!isAuthorized(request)) {
    return new Response("Unauthorized", { status: 401 });
  }
  if (process.env.MARKETPLACE_RELEASE_ENABLED !== "true") {
    return NextResponse.json({ ok: true, enabled: false });
  }

  // Leitura em tempo de execução: o Turbopack troca pelo valor do build até
  // leituras por alias (const env = process.env; env["NEXT_PUBLIC_..."]) --
  // verificado no bundle. Reflect.get não é avaliado estaticamente.
  const supabaseUrl: unknown = Reflect.get(process.env, "NEXT_PUBLIC_SUPABASE_URL");
  if (!isConfirmedStagingSupabaseUrl(supabaseUrl)) {
    console.error("release-balances cron:", { stage: "staging_guard", code: "STAGING_GUARD_REJECTED" });
    return NextResponse.json({ ok: false, enabled: true, code: "STAGING_GUARD_REJECTED" }, { status: 500 });
  }

  const deadline = performance.now() + TIME_BUDGET_MS;
  const stats = {
    listed: 0, released: 0, releasedCents: 0, replayed: 0,
    failed: 0, indeterminate: 0, duplicateSkipped: 0,
    failuresByCode: {} as Record<string, number>,
  };
  const fail = (code: string) => {
    console.error("release-balances cron:", { stage: "list", code });
    return NextResponse.json({ ok: false, enabled: true, code, ...stats }, { status: 500 });
  };

  let admin: ReturnType<typeof createAdminClient>;
  try {
    admin = createAdminClient(supabaseUrl);
  } catch {
    console.error("release-balances cron:", { stage: "admin_client", code: "ADMIN_CLIENT_UNAVAILABLE" });
    return NextResponse.json({ ok: false, enabled: true, code: "ADMIN_CLIENT_UNAVAILABLE" }, { status: 500 });
  }

  const seen = new Set<string>();
  let cursor: Candidate | null = null;
  let stopped: "done" | "max_items" | "time_budget" = "done";

  pages: while (true) {
    if (performance.now() >= deadline) { stopped = "time_budget"; break; }
    const args: Record<string, unknown> = cursor
      ? { p_limit: PAGE_SIZE, p_after_service_at: cursor.serviceAt, p_after_reservation_id: cursor.reservationId }
      : { p_limit: PAGE_SIZE };
    const listed = await untilDeadline(deadline, (signal) => admin.rpc(LIST_FN, args).abortSignal(signal));
    if (listed.threw || listed.value?.error) {
      if (listed.aborted) { stopped = "time_budget"; break; }
      return fail(listed.threw ? "UNRECOGNIZED" : safeDbErrorCode(listed.value?.error));
    }
    const candidates = parseCandidates(listed.value?.data);
    if (!candidates) return fail("UNEXPECTED_RESULT");
    stats.listed += candidates.length;

    for (const c of candidates) {
      if (performance.now() >= deadline) { stopped = "time_budget"; break pages; }
      if (seen.has(c.reservationId)) { stats.duplicateSkipped++; continue; }
      seen.add(c.reservationId);

      const r = await untilDeadline(deadline, (signal) =>
        admin.rpc(RELEASE_FN, { p_reservation_id: c.reservationId }).abortSignal(signal)
      );
      const parsed = !r.threw && !r.value?.error ? parseRelease(r.value?.data, c.reservationId) : null;
      if (parsed) {
        if (parsed.replay) stats.replayed++;
        else { stats.released++; stats.releasedCents += parsed.cents; }
        continue;
      }
      // erro com código = recusa confirmada pelo banco/PostgREST (a transação
      // não gravou), mesmo que o prazo tenha vencido junto; sem código =
      // transporte (o PostgREST encapsula falha de rede com code vazio). Sem
      // resposta conclusiva -> indeterminate.
      const dbCode = r.value?.error?.code;
      const confirmedDbError = !r.threw && typeof dbCode === "string" && dbCode !== "";
      if (!confirmedDbError && (r.aborted || r.threw || r.value?.error)) {
        stats.indeterminate++;
        console.warn("release-balances cron/item:", { reservationId: c.reservationId, outcome: "indeterminate" });
        continue;
      }
      const code = r.value?.error ? safeDbErrorCode(r.value.error) : "UNEXPECTED_RESULT";
      stats.failed++;
      stats.failuresByCode[code] = (stats.failuresByCode[code] ?? 0) + 1;
      console.warn("release-balances cron/item:", { reservationId: c.reservationId, outcome: "failed", code });
    }

    // o prazo pode ter vencido durante a última chamada da página
    if (performance.now() >= deadline) { stopped = "time_budget"; break; }
    if (candidates.length < PAGE_SIZE) break;
    if (stats.listed >= MAX_ITEMS) { stopped = "max_items"; break; }
    cursor = candidates[candidates.length - 1];
  }

  return NextResponse.json({ ok: true, enabled: true, stopped, ...stats });
}
