import { describe, it, expect, beforeEach, vi } from "vitest";
import { NextRequest } from "next/server";

// Exceção do proxy de sessão para o cron de liberação de saldo: só o caminho
// EXATO /api/cron/release-balances passa sem sessão e sem consultar o
// Supabase Auth (a rota se autentica pelo CRON_SECRET). Qualquer variante
// continua exigindo sessão.

const getUser = vi.fn();
vi.mock("@supabase/ssr", () => ({
  createServerClient: vi.fn(() => ({ auth: { getUser } })),
}));

beforeEach(() => {
  getUser.mockReset();
  getUser.mockResolvedValue({ data: { user: null } });
});

async function hit(path: string) {
  const { updateSession } = await import("./middleware");
  return updateSession(new NextRequest(`https://nauticflow.test${path}`));
}

describe("updateSession -- cron de liberação de saldo", () => {
  it("caminho exato passa sem redirecionar e sem consultar a sessão", async () => {
    const res = await hit("/api/cron/release-balances");
    expect(res.headers.get("location")).toBeNull();
    expect(res.status).toBe(200);
    expect(getUser).not.toHaveBeenCalled();
  });

  it.each([
    "/api/cron/release-balances/x",
    "/api/cron/release-balances-x",
    "/API/cron/release-balances",
    "/api/cron/Release-Balances",
    "/api/cron/release%2Dbalances",
    "/api/cron/outra",
    "/api/cron",
  ])("%s sem sessão vai para /login", async (path) => {
    const res = await hit(path);
    expect(new URL(res.headers.get("location") ?? "", "https://x").pathname).toBe("/login");
    expect(getUser).toHaveBeenCalledTimes(1);
  });

  it("cron da agenda continua liberado sem sessão", async () => {
    const res = await hit("/api/cron/extend-schedules");
    expect(res.headers.get("location")).toBeNull();
  });
});
