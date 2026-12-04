import { describe, it, expect, beforeEach, afterEach, vi } from "vitest";

// createAdminClient: a rota de liberação passa a URL já validada pela trava
// de homologação; os demais chamadores continuam sem argumento (env).

vi.mock("server-only", () => ({}));
const createClient = vi.fn((..._args: unknown[]) => ({}));
vi.mock("@supabase/supabase-js", () => ({ createClient: (...args: unknown[]) => createClient(...args) }));

const ORIGINAL = { url: process.env.NEXT_PUBLIC_SUPABASE_URL, key: process.env.SUPABASE_SERVICE_ROLE_KEY };
const restoreEnv = (name: string, value: string | undefined) => {
  if (value === undefined) delete process.env[name];
  else process.env[name] = value;
};

beforeEach(() => {
  createClient.mockClear();
  process.env.NEXT_PUBLIC_SUPABASE_URL = "https://env-default.example.test";
  process.env.SUPABASE_SERVICE_ROLE_KEY = "fake-service-role-key";
});

afterEach(() => {
  restoreEnv("NEXT_PUBLIC_SUPABASE_URL", ORIGINAL.url);
  restoreEnv("SUPABASE_SERVICE_ROLE_KEY", ORIGINAL.key);
});

describe("createAdminClient", () => {
  it("usa a URL recebida, e não a do ambiente, quando o chamador a informa", async () => {
    const { createAdminClient } = await import("./admin");
    createAdminClient("https://validated.example.test");
    expect(createClient).toHaveBeenCalledTimes(1);
    expect(createClient.mock.calls[0][0]).toBe("https://validated.example.test");
    expect(createClient.mock.calls[0][1]).toBe("fake-service-role-key");
  });

  it("sem argumento mantém o comportamento atual (URL do ambiente)", async () => {
    const { createAdminClient } = await import("./admin");
    createAdminClient();
    expect(createClient.mock.calls[0][0]).toBe("https://env-default.example.test");
  });
});
