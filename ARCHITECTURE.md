# NauticFlow — Arquitetura atual

## Produto

NauticFlow é um SaaS multiempresa para operadores de turismo náutico. O fluxo operacional é:

```text
Embarcação → Passeio → Saída → Reserva → Passageiros → Manifesto/Voucher
```

## Stack confirmada no `package.json`

- Next.js 16.3.x com App Router.
- React 19.1.x.
- TypeScript 5.6.x.
- Tailwind CSS.
- Supabase: Auth, Postgres, PostgREST, Storage, RLS, triggers e funções PL/pgSQL.
- Vercel para deploy.
- Sentry para monitoramento.
- Resend para e-mails.
- Asaas para cobrança recorrente/Pix.

O README e partes de `DOCUMENTACAO.md` ainda mencionam Next 14/React 18 em trechos históricos. Confirme sempre `package.json`, lockfile, código e migrations antes de atualizar versões.

## Isolamento multiempresa

Cada empresa é um tenant identificado por `company_id`. O isolamento deve existir no banco por RLS, além das checagens no servidor. IDs recebidos de formulários ou APIs não podem ser confiados sem confirmar a empresa proprietária do registro relacionado.

Regras críticas ficam no PostgreSQL: capacidade comercial, vagas concorrentes, limite de passageiros, horário de saída, vínculos entre empresas e outras invariantes de negócio.

## Áreas principais

- `src/app/(app)/`: dashboard, reservas, agenda, saídas, clientes, embarcações, parceiros, passeios, financeiro, relatórios, equipe e configurações.
- `src/app/admin/`: operações do super administrador.
- `src/app/api/public/`: API pública consumida pelo ToursFlow.
- `src/app/api/marketplace/`: integração de reservas do marketplace.
- `src/app/api/webhooks/asaas/`: confirmações de cobrança.
- `src/lib/`: Supabase, perfil, assinatura, API pública e regras compartilhadas.
- `supabase/migrations/`: schema e regras versionadas do banco.
- `docs/PUBLIC-API-CONTRACT.md`: contrato público atual para o ToursFlow.

## Integrações

- ToursFlow: marketplace público; consome passeios, destinos, categorias, saídas e registra reservas pela API. É dono da política de cancelamento/reembolso; o NauticFlow grava na reserva um snapshot imutável da política aceita (migration 0080, `docs/PUBLIC-API-CONTRACT.md` seção 12).
- Asaas: checkout, assinaturas e webhooks de pagamento.
- Resend: e-mails transacionais.
- Sentry: erros e observabilidade.
- Open-Meteo/OpenAI podem existir em fluxos específicos; confirme uso no código antes de assumir dependência obrigatória.

## Segurança e operação

- Supabase service role somente no servidor/webhook/admin; nunca no bundle do navegador.
- RLS, grants e triggers devem ser tratados como parte do contrato de segurança.
- Reserva do marketplace tem identidade imutável no banco (`source`, `idempotency_key`, `request_fingerprint`, `company_id`) e não pode ser apagada, só cancelada (migration 0080) — a policy RLS de `reservations` é ampla (`for all`), então invariantes por coluna vivem em triggers. Reserva marketplace só nasce pelas RPCs `create_marketplace_booking` (marca transacional `nauticflow.marketplace_booking_insert` exigida pelo trigger, não lista de papéis).
- Testes de banco (pgTAP) ficam em `supabase/tests/database/` e rodam só no Supabase local (`supabase test db --local`).
- Webhooks precisam autenticar o token e manter idempotência.
- Não expor detalhes internos ou stack traces em respostas públicas.
- Logs do Sentry via `logSecurityEvent` e os `console.error` dos fluxos de pagamento, assinatura, saque e reembolso real (rota de pagamento marketplace, `billing-actions.ts`, `withdrawal-actions.ts`, `refund-provider-actions.ts`) levam só códigos (`SQLSTATE`, `PGRST*`, `PROVIDER_HTTP_<status>`, constantes fixas e tokens de `RAISE` `P0001` de uma **lista fechada** em `src/lib/safe-log-codes.ts`, conferida nas migrations locais), nunca mensagem de banco ou descrição do Asaas. `P0001` sozinho não torna a mensagem confiável: token fora da lista vira só `P0001`, e `logSecurityEvent` troca `errorCode` desconhecido por `UNRECOGNIZED`. Token SQL novo que deva aparecer em log precisa entrar na lista, com teste. Outros `console.*` do projeto não foram revisados por essa regra.
- Replay por `idempotency_key` com índice único global precisa serializar a chave antes da leitura e conferir empresa, reserva, motivo e override legal antes de devolver o registro existente; divergência é `IDEMPOTENCY_KEY_CONFLICT`, não novo registro. A migration 0091 obtém advisory transaction lock da chave antes da consulta, seguido das travas financeiras já existentes quando houver criação. Correção commitada em `07d7e70` e integrada à main LOCAL; pgTAP 19/19 e concorrência `e1,e2` aprovados no laboratório parcial. Não comprova cadeia completa, catálogo remoto nem liberação de refunds (ver `TASKS.md` e `supabase/tests/README.md`).
- Valores em reais vindos do Asaas ou do formulário de saque viram centavos por `src/lib/provider-amount.ts` (inválido nunca é arredondado).
- Server Actions de dinheiro checam papel no servidor: checkout/troca de plano só `company_admin`/`super_admin`; reembolso real só `requireSuperAdminAction` (super_admin com aal2).
- A action `grantStagingTrial` é um acesso temporário de teste, separado de pagamento: exige super_admin + MFA, flag opt-in e URL do projeto Supabase Staging, e chama a RPC `grant_staging_trial` apenas pelo cliente server-side `service_role`. A migration local 0092 faz a verificação do vínculo da empresa sob `FOR UPDATE`, depois bloqueia a assinatura, confere elegibilidade, estende por 168 horas e registra a auditoria na mesma transação; erros de auditoria desfazem a extensão. Recusa vínculo Asaas, assinatura não ativa/vencida ou já vinculada e perfil que não seja `super_admin`. Migration 0092 e teste pgTAP são somente locais; há registro de 27/27 no ensaio parcial com grants exclusivos de teste (ver supabase/tests/README.md). A cadeia integral e a corrida real d1/d2 não foram validadas; nenhuma configuração de flag remota foi feita nesta etapa. Nenhuma ativação remota é autorizada.
- Não aplicar migrations diretamente sem confirmar ambiente e ordem.
- O ambiente de produção e o Sandbox do Asaas não devem ser confundidos.
- Trava de ambiente Asaas no transporte comum (`asaasFetch` em `src/lib/asaas.ts`), cobrindo SaaS, verificação do webhook, saque real e marketplace: `ASAAS_API_URL` ausente/vazio = Sandbox; só aceita exatamente `https://api-sandbox.asaas.com/v3` ou `https://api.asaas.com/v3` (barra final opcional; comparação textual exata, sem `new URL()`, então recusa outro host, http, credenciais, porta — inclusive `:443` explícita —, query, fragmento, maiúsculas, `\`, segmentos `.`/`..` e outro caminho). O endpoint de Produção só é chamado quando `VERCEL_ENV=production` e `VERCEL_TARGET_ENV` está ausente ou é `production`; `NODE_ENV` não é usado. Recusa antes do `fetch`, com erro genérico sem URL/variável/chave; no webhook vira falha `retryable` (503). O guard `MARKETPLACE_PAYMENTS_MODE` usa a mesma validação exata (antes era substring `sandbox`). Implementado e testado só localmente; valores da Vercel e o vínculo chave↔conta Sandbox/Produção não verificados.
- Mudanças normais devem passar por preview/branch antes de `main`; correções de segurança urgentes são exceção controlada.
