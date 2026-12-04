import { describe, expect, it, vi } from "vitest";
import { createElement } from "react";
import { renderToStaticMarkup } from "react-dom/server";

// A server action real não participa da renderização; mockada para não
// carregar código de servidor (Supabase/Asaas) no teste.
vi.mock("./payout-actions", () => ({ setPayoutAccount: vi.fn() }));

import { PayoutAccountForm } from "./payout-account-ui";

function render(): string {
  return renderToStaticMarkup(createElement(PayoutAccountForm, { hasExisting: false }));
}

// Nome acessível vindo de <label for="id">: o placeholder não conta.
function labelTextFor(html: string, fieldTag: "select" | "input", name: string): string | null {
  const field = html.match(new RegExp(`<${fieldTag}\\b[^>]*\\bname="${name}"[^>]*>`));
  if (!field) throw new Error(`campo ${name} não renderizado`);
  const id = field[0].match(/\bid="([^"]+)"/)?.[1];
  if (!id) return null;
  const escaped = id.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
  const label = html.match(new RegExp(`<label\\b[^>]*\\bfor="${escaped}"[^>]*>([^<]*)</label>`));
  return label ? label[1] : null;
}

describe("PayoutAccountForm — nomes acessíveis", () => {
  it("associa o rótulo 'Tipo de chave' ao seletor de tipo de documento", () => {
    expect(labelTextFor(render(), "select", "pix_key_type")).toBe("Tipo de chave");
  });

  it("associa o rótulo 'Chave Pix' ao campo da chave Pix", () => {
    expect(labelTextFor(render(), "input", "pix_key_value")).toBe("Chave Pix");
  });
});
