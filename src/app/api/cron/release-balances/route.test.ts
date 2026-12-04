import { describe, it, expect, beforeEach, afterEach, vi } from "vitest";

// GET /api/cron/release-balances -- liberação de saldo bloqueado do
// marketplace em lote (0098). Só lógica da rota: o cliente admin é falso e
// devolve o que cada teste define. A revalidação real de cada reserva fica
// em release_marketplace_reservation_balance (pgTAP da 0098).

type Call = { fn: string; args: Record<string, unknown>; signal: AbortSignal | null };
type Handler = (args: Record<string, unknown>, signal: AbortSignal) => unknown;

const calls: Call[] = [];
let listHandler: Handler;
let releaseHandler: Handler;

function fakeAdmin(_url?: string) {
  return {
    rpc(fn: string, args: Record<string, unknown>) {
      const call: Call = { fn, args, signal: null };
      calls.push(call);
      return {
        abortSignal(signal: AbortSignal) {
          call.signal = signal;
          const h = fn === "list_marketplace_releasable_reservations" ? listHandler : releaseHandler;
          return Promise.resolve().then(() => h(args, signal));
        },
      };
    },
  };
}

const createAdminClient = vi.fn(fakeAdmin);
vi.mock("@/lib/supabase/admin", () => ({ createAdminClient: (url?: string) => createAdminClient(url) }));

const SECRET = "cron-secret-for-tests-0123456789";
// Supabase Staging confirmado (o mesmo ref de src/lib/staging-trial.ts).
const STAGING_REF = "ddlgkrpjzmtgmoucangh";
const STAGING_URL = `https://${STAGING_REF}.supabase.co`;
const PRODUCTION_URL = "https://gggpihphjjxndpfntnvm.supabase.co";
// chave fictícia: só serve para provar que nada a expõe
const KEY_SENTINEL = "service-role-sentinel-NFKEY-0123456789";
const ORIGINAL = {
  secret: process.env.CRON_SECRET,
  flag: process.env.MARKETPLACE_RELEASE_ENABLED,
  url: process.env.NEXT_PUBLIC_SUPABASE_URL,
  key: process.env.SUPABASE_SERVICE_ROLE_KEY,
};
const restoreEnv = (name: string, value: string | undefined) => {
  if (value === undefined) delete process.env[name];
  else process.env[name] = value;
};
const realFetch = globalThis.fetch;
let fetchSpy: ReturnType<typeof vi.fn>;
let warn: ReturnType<typeof vi.spyOn>;
let error: ReturnType<typeof vi.spyOn>;

beforeEach(() => {
  calls.length = 0;
  createAdminClient.mockClear();
  createAdminClient.mockImplementation(fakeAdmin);
  process.env.CRON_SECRET = SECRET;
  process.env.MARKETPLACE_RELEASE_ENABLED = "true";
  process.env.NEXT_PUBLIC_SUPABASE_URL = STAGING_URL;
  process.env.SUPABASE_SERVICE_ROLE_KEY = KEY_SENTINEL;
  listHandler = () => ({ data: [], error: null });
  releaseHandler = (args) => ok(args.p_reservation_id as string, 13000);
  fetchSpy = vi.fn();
  globalThis.fetch = fetchSpy as unknown as typeof fetch;
  warn = vi.spyOn(console, "warn").mockImplementation(() => {});
  error = vi.spyOn(console, "error").mockImplementation(() => {});
});

afterEach(() => {
  restoreEnv("CRON_SECRET", ORIGINAL.secret);
  restoreEnv("MARKETPLACE_RELEASE_ENABLED", ORIGINAL.flag);
  restoreEnv("NEXT_PUBLIC_SUPABASE_URL", ORIGINAL.url);
  restoreEnv("SUPABASE_SERVICE_ROLE_KEY", ORIGINAL.key);
  globalThis.fetch = realFetch;
  vi.restoreAllMocks();
  vi.useRealTimers();
});

const id = (n: number) => `00000000-0000-4000-8000-${String(n).padStart(12, "0")}`;
// horário como o PostgREST devolve timestamptz: microssegundos e offset
const at = (n: number) => `2026-12-01T12:00:${String(n % 60).padStart(2, "0")}.123456+00:00`;
const item = (n: number, serviceAt = at(n)) => ({
  reservation_id: id(n), company_id: id(9000), payment_id: id(8000 + n), service_at_snapshot: serviceAt, releasable_cents: 13000,
});
const ok = (reservationId: string, cents: number, replay = false) => ({
  data: [{ reservation_id: reservationId, released_cents: cents, is_replay: replay }], error: null,
});
const page = (from: number, count: number) => Array.from({ length: count }, (_, i) => item(from + i));

function req(opts: { auth?: string | null; method?: string } = {}) {
  const headers: Record<string, string> = {};
  const auth = opts.auth === undefined ? `Bearer ${SECRET}` : opts.auth;
  if (auth !== null) headers.authorization = auth;
  return new Request("https://nauticflow.test/api/cron/release-balances", { method: opts.method ?? "GET", headers });
}

async function run(r = req()) {
  const { GET } = await import("./route");
  const res = await GET(r);
  const text = await res.text();
  return { status: res.status, text, json: (() => { try { return JSON.parse(text); } catch { return null; } })() };
}

const listCalls = () => calls.filter((c) => c.fn === "list_marketplace_releasable_reservations");
const releaseCalls = () => calls.filter((c) => c.fn === "release_marketplace_reservation_balance");
const logged = () => JSON.stringify([...warn.mock.calls, ...error.mock.calls]);

describe("autenticação", () => {
  it.each([
    ["segredo ausente", undefined, `Bearer undefined`],
    ["segredo vazio", "", "Bearer "],
    ["sem header", SECRET, null],
    ["segredo errado", SECRET, `Bearer ${"x".repeat(SECRET.length)}`],
    ["tamanho diferente", SECRET, `Bearer ${SECRET}x`],
    ["esquema minúsculo", SECRET, `bearer ${SECRET}`],
    ["só o segredo, sem Bearer", SECRET, SECRET],
  ])("%s -> 401 sem criar o cliente do banco", async (_label, secret, auth) => {
    if (secret === undefined) delete process.env.CRON_SECRET;
    else process.env.CRON_SECRET = secret;
    const { status, text } = await run(req({ auth }));
    expect(status).toBe(401);
    expect(createAdminClient).not.toHaveBeenCalled();
    expect(calls).toHaveLength(0);
    if (secret) expect(text).not.toContain(secret);
  });
});

describe("HEAD", () => {
  // o handler nem recebe a requisição: com ou sem Authorization, sempre 405
  it("-> 405 sem tocar o banco, mesmo com a flag ligada", async () => {
    const { HEAD } = await import("./route");
    const res = await HEAD();
    expect(res.status).toBe(405);
    expect(res.headers.get("allow")).toBe("GET");
    expect(createAdminClient).not.toHaveBeenCalled();
    expect(calls).toHaveLength(0);
  });
});

describe("trava de homologação (Supabase Staging)", () => {
  it.each([["sem barra final", STAGING_URL], ["com barra final", `${STAGING_URL}/`]])(
    "flag ligada + URL exata do Staging %s -> cria o cliente com essa mesma URL",
    async (_l, url) => {
      process.env.NEXT_PUBLIC_SUPABASE_URL = url;
      const { status, json } = await run();
      expect(status).toBe(200);
      expect(json).toMatchObject({ ok: true, enabled: true, stopped: "done" });
      expect(createAdminClient).toHaveBeenCalledTimes(1);
      expect(createAdminClient).toHaveBeenCalledWith(url);
    }
  );

  it.each([
    ["ausente", undefined],
    ["vazia", ""],
    ["só espaços", "   "],
    ["Staging com espaço antes", ` ${STAGING_URL}`],
    ["Staging com espaço depois", `${STAGING_URL} `],
    ["Staging com quebra de linha", `${STAGING_URL}\n`],
    ["http em vez de https", `http://${STAGING_REF}.supabase.co`],
    ["host em maiúsculas", `https://${STAGING_REF.toUpperCase()}.SUPABASE.CO`],
    ["esquema em maiúsculas", `HTTPS://${STAGING_REF}.supabase.co`],
    ["porta 443 explícita", `${STAGING_URL}:443`],
    ["outra porta", `${STAGING_URL}:8443`],
    ["com usuário e senha", `https://user:pw@${STAGING_REF}.supabase.co`],
    ["com caminho", `${STAGING_URL}/rest/v1`],
    ["duas barras finais", `${STAGING_URL}//`],
    ["com query", `${STAGING_URL}?x=1`],
    ["com fragmento", `${STAGING_URL}#x`],
    ["host terminado em ponto", `${STAGING_URL}.`],
    ["Production", PRODUCTION_URL],
    ["Production com barra final", `${PRODUCTION_URL}/`],
    ["outro projeto", "https://another-project.supabase.co"],
    ["ref como subdomínio de outro host", `https://${STAGING_REF}.supabase.co.evil.example`],
    ["ref no caminho de outro host", `https://evil.example/${STAGING_REF}.supabase.co`],
    ["ref em outro domínio", `https://${STAGING_REF}.supabase.in`],
    ["malformada", "not-a-url"],
    ["duas URLs", `${STAGING_URL},${PRODUCTION_URL}`],
  ])("flag ligada + URL %s -> recusa antes do cliente, sem expor valores", async (_l, url) => {
    restoreEnv("NEXT_PUBLIC_SUPABASE_URL", url);
    const { status, json, text } = await run();
    expect(status).toBe(500);
    expect(json).toEqual({ ok: false, enabled: true, code: "STAGING_GUARD_REJECTED" });
    expect(createAdminClient).not.toHaveBeenCalled();
    expect(calls).toHaveLength(0);
    expect(fetchSpy).not.toHaveBeenCalled();
    expect(error.mock.calls).toEqual([
      ["release-balances cron:", { stage: "staging_guard", code: "STAGING_GUARD_REJECTED" }],
    ]);
    expect(warn).not.toHaveBeenCalled();
    for (const out of [text, logged()]) {
      expect(out).not.toContain(KEY_SENTINEL);
      expect(out).not.toContain(STAGING_REF);
      expect(out).not.toContain("gggpihphjjxndpfntnvm");
      expect(out.toLowerCase()).not.toContain("supabase.co");
      expect(out).not.toContain("evil.example");
    }
  });

  it.each([[undefined], ["false"], ["TRUE"], ["1"], [" true"]])(
    "flag %s + URL de Production -> resposta desligada de sempre, sem cliente nem log",
    async (flag) => {
      restoreEnv("MARKETPLACE_RELEASE_ENABLED", flag);
      process.env.NEXT_PUBLIC_SUPABASE_URL = PRODUCTION_URL;
      const { status, json } = await run();
      expect(status).toBe(200);
      expect(json).toEqual({ ok: true, enabled: false });
      expect(createAdminClient).not.toHaveBeenCalled();
      expect(calls).toHaveLength(0);
      expect(fetchSpy).not.toHaveBeenCalled();
      expect(error).not.toHaveBeenCalled();
      expect(warn).not.toHaveBeenCalled();
    }
  );

  it("flag desligada + URL ausente -> resposta desligada de sempre, sem cliente", async () => {
    delete process.env.MARKETPLACE_RELEASE_ENABLED;
    delete process.env.NEXT_PUBLIC_SUPABASE_URL;
    const { status, json } = await run();
    expect(status).toBe(200);
    expect(json).toEqual({ ok: true, enabled: false });
    expect(createAdminClient).not.toHaveBeenCalled();
    expect(error).not.toHaveBeenCalled();
  });

  it("autenticação inválida vem antes da trava: 401 mesmo com URL de Production, sem log", async () => {
    process.env.NEXT_PUBLIC_SUPABASE_URL = PRODUCTION_URL;
    const { status } = await run(req({ auth: "Bearer errado" }));
    expect(status).toBe(401);
    expect(createAdminClient).not.toHaveBeenCalled();
    expect(error).not.toHaveBeenCalled();
    expect(warn).not.toHaveBeenCalled();
  });

  it("HEAD -> 405 mesmo com flag ligada e URL de Production", async () => {
    process.env.NEXT_PUBLIC_SUPABASE_URL = PRODUCTION_URL;
    const { HEAD } = await import("./route");
    const res = await HEAD();
    expect(res.status).toBe(405);
    expect(createAdminClient).not.toHaveBeenCalled();
    expect(error).not.toHaveBeenCalled();
  });
});

describe("flag MARKETPLACE_RELEASE_ENABLED", () => {
  it.each([[undefined], ["false"], ["TRUE"], ["1"], [" true"], ["true "]])("%s -> 200 desligada, sem cliente do banco", async (flag) => {
    if (flag === undefined) delete process.env.MARKETPLACE_RELEASE_ENABLED;
    else process.env.MARKETPLACE_RELEASE_ENABLED = flag;
    const { status, json } = await run();
    expect(status).toBe(200);
    expect(json).toEqual({ ok: true, enabled: false });
    expect(createAdminClient).not.toHaveBeenCalled();
  });
});

describe("lote", () => {
  it("lista sem cursor com p_limit 50 e libera cada reserva, na ordem, só pelo id", async () => {
    listHandler = () => ({ data: page(1, 3), error: null });
    const { status, json } = await run();
    expect(status).toBe(200);
    expect(listCalls().map((c) => c.args)).toEqual([{ p_limit: 50 }]);
    expect(releaseCalls().map((c) => c.args)).toEqual([1, 2, 3].map((n) => ({ p_reservation_id: id(n) })));
    expect(calls.every((c) => c.signal instanceof AbortSignal)).toBe(true);
    expect(json).toMatchObject({
      ok: true, enabled: true, stopped: "done", listed: 3, released: 3, releasedCents: 39000,
      replayed: 0, failed: 0, indeterminate: 0, duplicateSkipped: 0, failuresByCode: {},
    });
  });

  it("falha individual não interrompe as demais; replay não conta; transporte perdido fica indeterminado", async () => {
    listHandler = () => ({ data: page(1, 7), error: null });
    releaseHandler = (args) => {
      const n = Number(String(args.p_reservation_id).slice(-2));
      switch (n) {
        case 2: return ok(id(2), 13000, true);
        case 3: return { data: null, error: { code: "P0001", message: "REFUND_PENDING" } };
        case 4: throw new Error("socket hang up");
        case 5: return { data: [], error: null };
        case 6: return { data: [{ reservation_id: id(6), released_cents: "13000", is_replay: false }], error: null };
        default: return ok(id(n), 9000);
      }
    };
    const { status, json } = await run();
    expect(status).toBe(200);
    expect(releaseCalls()).toHaveLength(7);
    // 4 (exceção de transporte) não prova nada sobre a transação: indeterminada
    expect(json).toMatchObject({
      stopped: "done", listed: 7, released: 2, releasedCents: 18000, replayed: 1, failed: 3, indeterminate: 1,
    });
    expect(json.failuresByCode).toEqual({ REFUND_PENDING: 1, UNEXPECTED_RESULT: 2 });
  });

  it.each([
    ["erro sem código (falha de rede encapsulada pelo PostgREST)", { code: "", message: "TypeError: fetch failed NFSYNTH" }],
    ["erro sem campo code", { message: "FetchError NFSYNTH" }],
  ])("%s antes do prazo -> indeterminada, não falha", async (_l, err) => {
    listHandler = () => ({ data: page(1, 2), error: null });
    releaseHandler = (args) => (args.p_reservation_id === id(1) ? { data: null, error: err } : ok(id(2), 100));
    const { json } = await run();
    expect(json).toMatchObject({ stopped: "done", released: 1, failed: 0, indeterminate: 1 });
    expect(json.failuresByCode).toEqual({});
    expect(logged()).not.toContain("NFSYNTH");
  });

  it("rejeita resultado com mais de uma linha, centavos não positivos ou is_replay não booleano", async () => {
    listHandler = () => ({ data: page(1, 3), error: null });
    releaseHandler = (args) => {
      const n = Number(String(args.p_reservation_id).slice(-2));
      if (n === 1) return { data: [ok(id(1), 1).data[0], ok(id(1), 1).data[0]], error: null };
      if (n === 2) return ok(id(2), 0);
      return { data: [{ reservation_id: id(3), released_cents: 5, is_replay: "false" }], error: null };
    };
    const { json } = await run();
    expect(json).toMatchObject({ released: 0, releasedCents: 0, failed: 3, failuresByCode: { UNEXPECTED_RESULT: 3 } });
  });

  it("não expõe mensagens brutas, details, hint nem ids na resposta; o log só tem id e código", async () => {
    const pii = "cpf 52998224725 nfsynth.cliente@example.invalid";
    listHandler = () => ({ data: page(1, 2), error: null });
    releaseHandler = (args) => {
      if (args.p_reservation_id === id(1)) return { data: null, error: { code: "P0001", message: pii, details: `NFSYNTH ${pii}`, hint: "NFSYNTH" } };
      throw Object.assign(new Error(`NFSYNTH ${pii}`), { code: "NFSYNTH_52998224725" });
    };
    const { text, json } = await run();
    for (const s of ["52998224725", "example.invalid", "NFSYNTH", SECRET, id(1), id(2)]) expect(text).not.toContain(s);
    for (const s of ["52998224725", "example.invalid", "NFSYNTH", SECRET]) expect(logged()).not.toContain(s);
    expect(logged()).toContain(id(1));
    expect(json.failuresByCode).toEqual({ P0001: 1 });
    expect(json.indeterminate).toBe(1);
  });

  it("pagina pelo último item (texto cru do horário, mesmo empatado e mesmo se falhou) até a página curta", async () => {
    const tie = "2026-12-01T13:00:00.654321-03:00";
    const p1 = page(1, 50);
    p1[48] = item(49, tie);
    p1[49] = item(50, tie);
    listHandler = (args) => {
      if (!("p_after_service_at" in args)) return { data: p1, error: null };
      if (args.p_after_reservation_id === id(50)) return { data: page(51, 50), error: null };
      return { data: page(101, 10), error: null };
    };
    releaseHandler = (args) =>
      args.p_reservation_id === id(50) ? { data: null, error: { code: "P0001", message: "PAYMENT_NOT_PAID" } } : ok(String(args.p_reservation_id), 100);
    const { json } = await run();
    expect(listCalls().map((c) => c.args)).toEqual([
      { p_limit: 50 },
      { p_limit: 50, p_after_service_at: tie, p_after_reservation_id: id(50) },
      { p_limit: 50, p_after_service_at: at(100), p_after_reservation_id: id(100) },
    ]);
    expect(releaseCalls()).toHaveLength(110);
    expect(json).toMatchObject({ stopped: "done", listed: 110, released: 109, failed: 1, failuresByCode: { PAYMENT_NOT_PAID: 1 } });
  });

  it("para em 200 reservas (4 páginas cheias) sem pedir a quinta", async () => {
    let next = 1;
    listHandler = () => {
      const p = page(next, 50);
      next += 50;
      return { data: p, error: null };
    };
    const { json } = await run();
    expect(listCalls()).toHaveLength(4);
    expect(releaseCalls()).toHaveLength(200);
    expect(json).toMatchObject({ stopped: "max_items", listed: 200, released: 200 });
  });

  it("reserva repetida na mesma execução não é liberada nem contada de novo", async () => {
    listHandler = (args) =>
      !("p_after_service_at" in args)
        ? { data: page(1, 50), error: null }
        : { data: [item(50), item(51)], error: null };
    const { json } = await run();
    expect(releaseCalls().filter((c) => c.args.p_reservation_id === id(50))).toHaveLength(1);
    expect(json).toMatchObject({ listed: 52, released: 51, duplicateSkipped: 1, releasedCents: 51 * 13000 });
  });
});

describe("prazo de 45 s", () => {
  beforeEach(() => {
    vi.useFakeTimers({ toFake: ["setTimeout", "clearTimeout", "performance"] });
  });

  it("não começa item novo depois do prazo", async () => {
    listHandler = () => ({ data: page(1, 5), error: null });
    releaseHandler = (args) => {
      vi.advanceTimersByTime(args.p_reservation_id === id(1) ? 44_000 : 1_500);
      return ok(String(args.p_reservation_id), 100);
    };
    const { json } = await run();
    expect(releaseCalls()).toHaveLength(2);
    expect(listCalls()).toHaveLength(1);
    expect(json).toMatchObject({ stopped: "time_budget", released: 2, indeterminate: 0 });
  });

  // Chamada pendente até o prazo. `started` resolve quando a chamada simulada
  // já começou e o ouvinte de abort está instalado: só então o relógio avança.
  let markStarted: () => void = () => {};
  let started: Promise<void> = Promise.resolve();
  beforeEach(() => {
    started = new Promise<void>((r) => { markStarted = r; });
  });
  const untilAbort = (signal: AbortSignal, settle: (resolve: (v: unknown) => void, reject: (e: unknown) => void) => void) =>
    new Promise((resolve, reject) => {
      signal.addEventListener("abort", () => settle(resolve, reject));
      markStarted();
    });
  async function runPastDeadline() {
    const p = run();
    await started;
    await vi.advanceTimersByTimeAsync(45_000);
    return p;
  }

  it.each([
    ["devolve erro de abort", (signal: AbortSignal) =>
      untilAbort(signal, (resolve) => resolve({ data: null, error: { code: "", message: "AbortError: This operation was aborted" } }))],
    ["lança AbortError", (signal: AbortSignal) =>
      untilAbort(signal, (_r, reject) => reject(Object.assign(new Error("This operation was aborted"), { name: "AbortError" })))],
  ])("liberação pendente interrompida no prazo (%s) fica indeterminada, não falha", async (_l, pending) => {
    listHandler = () => ({ data: page(1, 3), error: null });
    releaseHandler = (args, signal) => (args.p_reservation_id === id(2) ? pending(signal) : ok(String(args.p_reservation_id), 100));
    const { status, json } = await runPastDeadline();
    expect(status).toBe(200);
    expect(releaseCalls()).toHaveLength(2);
    expect(json).toMatchObject({ stopped: "time_budget", released: 1, failed: 0, indeterminate: 1, failuresByCode: {} });
    expect(logged()).toContain("indeterminate");
    expect(logged()).toContain(id(2));
  });

  it("recusa explícita do banco (REFUND_PENDING) que chega junto com o prazo conta como failed", async () => {
    listHandler = () => ({ data: page(1, 3), error: null });
    releaseHandler = (args, signal) =>
      args.p_reservation_id === id(2)
        ? untilAbort(signal, (resolve) => resolve({ data: null, error: { code: "P0001", message: "REFUND_PENDING" } }))
        : ok(String(args.p_reservation_id), 100);
    const { json } = await runPastDeadline();
    expect(releaseCalls()).toHaveLength(2);
    expect(json).toMatchObject({ stopped: "time_budget", released: 1, failed: 1, indeterminate: 0 });
    expect(json.failuresByCode).toEqual({ REFUND_PENDING: 1 });
  });

  it.each([
    ["página curta", 3, 1, 3],
    ["item 200 (4ª página cheia)", 50, 4, 200],
  ])("última reserva da %s interrompida pelo prazo -> time_budget, não done/max_items", async (_l, size, pages, releases) => {
    let next = 1;
    listHandler = () => {
      const p = page(next, size);
      next += size;
      return { data: p, error: null };
    };
    const lastId = id(releases);
    releaseHandler = (args, signal) =>
      args.p_reservation_id === lastId
        ? untilAbort(signal, (resolve) => resolve({ data: null, error: { code: "", message: "AbortError" } }))
        : ok(String(args.p_reservation_id), 100);
    const { json } = await runPastDeadline();
    expect(listCalls()).toHaveLength(pages);
    expect(releaseCalls()).toHaveLength(releases);
    expect(releaseCalls().at(-1)?.args).toEqual({ p_reservation_id: lastId });
    expect(json).toMatchObject({ stopped: "time_budget", listed: releases, released: releases - 1, indeterminate: 1, failed: 0 });
  });

  it("resposta válida que chega junto com o prazo conta como liberada", async () => {
    listHandler = () => ({ data: page(1, 2), error: null });
    releaseHandler = (args) => {
      vi.advanceTimersByTime(46_000);
      return ok(String(args.p_reservation_id), 100);
    };
    const { json } = await run();
    expect(json).toMatchObject({ stopped: "time_budget", released: 1, indeterminate: 0 });
  });

  it("lista pendente interrompida no prazo encerra sem liberar nada", async () => {
    listHandler = (_a, signal) => untilAbort(signal, (resolve) => resolve({ data: null, error: { code: "", message: "AbortError" } }));
    const { status, json } = await runPastDeadline();
    expect(status).toBe(200);
    expect(releaseCalls()).toHaveLength(0);
    expect(json).toMatchObject({ ok: true, stopped: "time_budget", listed: 0 });
  });
});

describe("falhas de infraestrutura", () => {
  it("cliente do banco indisponível -> 500 com código fixo, sem mensagem", async () => {
    createAdminClient.mockImplementation(() => { throw new Error(`NFSYNTH key ${SECRET}`); });
    const { status, text, json } = await run();
    expect(status).toBe(500);
    expect(json).toMatchObject({ ok: false, code: "ADMIN_CLIENT_UNAVAILABLE" });
    expect(text).not.toContain("NFSYNTH");
    expect(logged()).not.toContain("NFSYNTH");
  });

  it("erro da lista na 1ª página -> 500 com código sanitizado, sem liberar", async () => {
    listHandler = () => ({ data: null, error: { code: "42501", message: "NFSYNTH permission denied", details: "NFSYNTH" } });
    const { status, text, json } = await run();
    expect(status).toBe(500);
    expect(json).toMatchObject({ ok: false, code: "42501", listed: 0 });
    expect(releaseCalls()).toHaveLength(0);
    expect(text + logged()).not.toContain("NFSYNTH");
  });

  it("lista rejeitada na 2ª página -> 500 com as contagens da 1ª", async () => {
    listHandler = (args) => {
      if (!("p_after_service_at" in args)) return { data: page(1, 50), error: null };
      throw new Error("NFSYNTH fetch failed");
    };
    const { status, json } = await run();
    expect(status).toBe(500);
    expect(json).toMatchObject({ ok: false, code: "UNRECOGNIZED", listed: 50, released: 50 });
  });

  it("lista que devolve formato inesperado -> 500 UNEXPECTED_RESULT", async () => {
    listHandler = () => ({ data: [{ reservation_id: 7 }], error: null });
    const { status, json } = await run();
    expect(status).toBe(500);
    expect(json).toMatchObject({ ok: false, code: "UNEXPECTED_RESULT" });
    expect(releaseCalls()).toHaveLength(0);
  });
});

describe("rede", () => {
  it("nunca chama fetch (sem Asaas)", async () => {
    listHandler = () => ({ data: page(1, 3), error: null });
    const { json } = await run();
    expect(json.released).toBe(3);
    expect(fetchSpy).not.toHaveBeenCalled();
  });
});
