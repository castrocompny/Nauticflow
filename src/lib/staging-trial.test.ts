import { describe, expect, it } from "vitest";
import { canGrantStagingTrial, isConfirmedStagingSupabaseUrl, isStagingTrialGrantEnabled } from "./staging-trial";

const STAGING_URL = "https://ddlgkrpjzmtgmoucangh.supabase.co";
const NOW = new Date("2026-11-12T15:00:00.000Z");

describe("Staging trial safeguards", () => {
  it("is disabled unless the server-only flag is explicitly enabled", () => {
    expect(isStagingTrialGrantEnabled({ NEXT_PUBLIC_SUPABASE_URL: STAGING_URL })).toBe(false);
    expect(
      isStagingTrialGrantEnabled({
        NEXT_PUBLIC_SUPABASE_URL: STAGING_URL,
        NAUTICFLOW_STAGING_TRIALS_ENABLED: "true",
      })
    ).toBe(true);
  });

  it.each([
    ["production project", "https://gggpihphjjxndpfntnvm.supabase.co"],
    ["different Supabase project", "https://another-project.supabase.co"],
    ["insecure URL", "http://ddlgkrpjzmtgmoucangh.supabase.co"],
    ["malformed URL", "not-a-url"],
  ])("rejects %s even when the flag is enabled", (_label, url) => {
    expect(
      isStagingTrialGrantEnabled({
        NEXT_PUBLIC_SUPABASE_URL: url,
        NAUTICFLOW_STAGING_TRIALS_ENABLED: "true",
      })
    ).toBe(false);
  });

  it("permits only an expired active trial with no Asaas subscription", () => {
    expect(
      canGrantStagingTrial({
        status: "ativa",
        paidUntil: "2026-11-01T00:00:00.000Z",
        asaasSubscriptionId: null,
        now: NOW,
      })
    ).toBe(true);

    expect(
      canGrantStagingTrial({
        status: "ativa",
        paidUntil: "2026-11-13T00:00:00.000Z",
        asaasSubscriptionId: null,
        now: NOW,
      })
    ).toBe(false);
    expect(
      canGrantStagingTrial({
        status: "cancelada",
        paidUntil: "2026-11-01T00:00:00.000Z",
        asaasSubscriptionId: null,
        now: NOW,
      })
    ).toBe(false);
    expect(
      canGrantStagingTrial({
        status: "ativa",
        paidUntil: "2026-11-01T00:00:00.000Z",
        asaasSubscriptionId: "asaas_sub_example",
        now: NOW,
      })
    ).toBe(false);
    expect(
      canGrantStagingTrial({
        status: "ativa",
        paidUntil: null,
        asaasSubscriptionId: null,
        now: NOW,
      })
    ).toBe(false);
  });
});

describe("isConfirmedStagingSupabaseUrl (trava de homologação)", () => {
  it.each([[STAGING_URL], [`${STAGING_URL}/`]])("aceita só a URL exata do Staging: %s", (url) => {
    expect(isConfirmedStagingSupabaseUrl(url)).toBe(true);
  });

  it.each([
    [undefined], [null], [42], [{}], [""], ["   "],
    [` ${STAGING_URL}`], [`${STAGING_URL} `], [`${STAGING_URL}\n`],
    ["http://ddlgkrpjzmtgmoucangh.supabase.co"],
    ["https://DDLGKRPJZMTGMOUCANGH.supabase.co"],
    ["HTTPS://ddlgkrpjzmtgmoucangh.supabase.co"],
    [`${STAGING_URL}:443`], [`${STAGING_URL}//`], [`${STAGING_URL}/rest/v1`],
    [`${STAGING_URL}?x=1`], [`${STAGING_URL}#x`], [`${STAGING_URL}.`],
    ["https://user:pw@ddlgkrpjzmtgmoucangh.supabase.co"],
    ["https://gggpihphjjxndpfntnvm.supabase.co"],
    ["https://ddlgkrpjzmtgmoucangh.supabase.co.evil.example"],
    ["https://ddlgkrpjzmtgmoucangh.supabase.in"],
    ["not-a-url"],
  ])("recusa %j", (value) => {
    expect(isConfirmedStagingSupabaseUrl(value)).toBe(false);
  });
});
