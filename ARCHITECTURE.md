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
- Estorno do marketplace só é concluído pela confirmação do provider: `reconcile_marketplace_refund_webhook_event` (service_role) → `finalize_marketplace_refund_internal` (sem EXECUTE para nenhum papel, `SELECT … FOR UPDATE`). `complete_marketplace_refund_request` fica sem EXECUTE e sempre `FORBIDDEN` (migration 0093, só main LOCAL). Na rota do webhook o estorno roda antes da marca de dedupe e falha da RPC responde 500 para o Asaas reenviar; a idempotência vem do estado do pedido, como em transfer (0089) e settlement.
- Liberação de saldo do marketplace (`blocked` → `available`) só por `release_marketplace_reservation_balance` (service_role, por reserva; recusa com `REFUND_PENDING` enquanto houver estorno `pending`/`processing`/`manual_review` na reserva). **Não há disparador no repositório**: nenhuma chamada no app, em outra função SQL, gatilho, `pg_cron`/`pg_net` ou Edge Function; o único cron (`vercel.json:5` → `src/app/api/cron/extend-schedules/route.ts:45`) só estende a agenda; `finalizeDeparture` (`src/app/(app)/saidas/actions.ts:221`) só marca a saída `encerrada`. Produção (conferência somente leitura de 2026-12-03): sem `pg_cron`/`pg_net` no Supabase e só o cron da agenda no `vercel.json` do deploy atual -- disparador não encontrado nos locais consultados; versão instalada da função, painel da Vercel e agendadores externos não verificados. A 0096 (main LOCAL, sem commit) corrige colunas ambíguas que barravam essa função e `request_marketplace_withdrawal` (detalhes em `TASKS.md`).
- Saída `encerrada` é estado final no fluxo normal: a migration 0097 (main LOCAL, sem commit; não aplicada em nenhum ambiente remoto) cria o gatilho `trg_departure_finalized_guard` (`BEFORE UPDATE OF status` em `public.departures`), que recusa com `DEPARTURE_FINALIZED` qualquer mudança de `encerrada` para outro status, inclusive pelo app (RLS). Manter `encerrada`, editar outras colunas e as transições a partir dos demais estados não mudam. Correção excepcional de saída encerrada só por manutenção controlada (migration), nunca pelo app. A 2ª parte da 0097 (mesmo estado: só main LOCAL) recusa com `DEPARTURE_FINALIZED` excluir saída encerrada que tenha reservas (`trg_departure_finalized_delete_guard`; saída encerrada vazia, `clear_company_departures` e exclusão da empresa inteira continuam permitidas) e recria `release_marketplace_reservation_balance` com a ordem de travas advisory da reserva -> empresa (`for key share`) -> reserva (`for share`, só se ainda for da empresa travada), igual à ordem da exclusão da empresa em cascata; a saída não é travada. Empresa ou reserva inexistente, ou reserva que mudou de empresa, recusa com `BOOKING_NOT_FOUND` sem movimentar saldo. Evidência e limites em `TASKS.md`.
- Lista de reservas que podem liberar saldo (migration 0098, só main LOCAL, sem commit; não aplicada em nenhum ambiente remoto): `list_marketplace_releasable_reservations(p_limit, p_after_service_at, p_after_reservation_id)` é somente leitura (não grava ledger, não trava linhas, não chama a liberação). Função `STABLE SECURITY DEFINER` com `search_path` fixo e EXECUTE só para `service_role`, e a tabela de estornos continua sem SELECT para esse papel. Devolve só `reservation_id`, `company_id`, `payment_id`, `service_at_snapshot` e `releasable_cents`, de todas as empresas, então só serve ao serviço interno. Os critérios são os de `release_marketplace_reservation_balance`: exclui reserva já liberada (que a liberação trataria como replay); exige reserva confirmada, nenhum estorno `pending`/`processing`/`manual_review` da reserva, último pagamento `paid`, saída `encerrada`, `service_at_snapshot + 24 h <= now()` e saldo `blocked` da reserva > 0 (líquido de estorno parcial). Limite de 1 a 200; nulo ou fora disso → `INVALID_LIMIT`, cursor incompleto → `INVALID_CURSOR` (ambos `22023`). Ordem `(service_at_snapshot, reservation_id)` e próxima página pelo cursor `>` dessa dupla; reservas bloqueadas não aparecem e não ocupam o lote. A 0098 também redefine a liberação mudando só a escolha do pagamento: o mais recente entre todos os status, por `created_at desc, id desc`, e só depois exige `paid` (antes, um empate de `created_at` entre `paid` e `failed` dependia do plano). Travas e resto do corpo são literais à 0097. A lista só indica candidatos e a liberação revalida tudo sob as travas. A lista é usada pela rota abaixo, ainda não agendada.
- Rota `GET /api/cron/release-balances` (`src/app/api/cron/release-balances/route.ts`, só main LOCAL, sem commit; NÃO agendada no `vercel.json` e desligada por padrão): libera em lote o saldo bloqueado usando as funções da 0098 pelo cliente admin (`service_role`). Acesso: `Authorization: Bearer $CRON_SECRET` obrigatório (comparação em tempo constante, como a rota da agenda); ausente/errado → 401 antes de tudo. `HEAD` → 405 (`Allow: GET`), porque o Next ligaria `HEAD` ao `GET`. Mesmo autenticada, só cria o cliente do banco com `MARKETPLACE_RELEASE_ENABLED` exatamente `"true"`; qualquer outro valor → 200 `{ok:true, enabled:false}`. No proxy de sessão (`src/lib/supabase/middleware.ts`), retorno antecipado só para o caminho exato, antes de `getUser()`; variações de caixa, encoding, sufixo ou outros `/api/cron/*` continuam exigindo sessão. Lote: páginas de 50 pela lista, no máximo 200 reservas e prazo de 45 s por execução (`maxDuration = 60`), com `AbortSignal` do tempo restante em cada chamada ao banco; uma chamada à liberação por reserva (uma transação, a função revalida tudo). Cursor avança pelo último item da página, com o horário exatamente como veio do PostgREST, mesmo se ele falhou, para que uma reserva problemática não bloqueie as demais; cada execução recomeça do início. Resultado por reserva: `released` (só com uma linha válida), `replayed` (nunca soma centavos), `failed` (recusa com código do banco/PostgREST, inclusive se chegar junto com o prazo) ou `indeterminate` (prazo ou transporte sem resposta conclusiva -- não prova rollback; o ledger fica correto, mas a contagem da execução não é recuperada). Prazo vencido sempre informa `stopped: "time_budget"`. Log só com id da reserva, resultado e código seguro (`safe-log-codes.ts` ganhou os tokens da liberação); resposta só com contagens. Falha do cliente admin ou da lista → 500 com código fixo/sanitizado. Não chama o Asaas. `.env.example` documenta `CRON_SECRET` (vazio) e `MARKETPLACE_RELEASE_ENABLED=false`.
- Valores em reais vindos do Asaas ou do formulário de saque viram centavos por `src/lib/provider-amount.ts` (inválido nunca é arredondado).
- Server Actions de dinheiro checam papel no servidor: checkout/troca de plano só `company_admin`/`super_admin`; reembolso real só `requireSuperAdminAction` (super_admin com aal2).
- A action `grantStagingTrial` é um acesso temporário de teste, separado de pagamento: exige super_admin + MFA, flag opt-in e URL do projeto Supabase Staging, e chama a RPC `grant_staging_trial` apenas pelo cliente server-side `service_role`. A migration local 0092 faz a verificação do vínculo da empresa sob `FOR UPDATE`, depois bloqueia a assinatura, confere elegibilidade, estende por 168 horas e registra a auditoria na mesma transação; erros de auditoria desfazem a extensão. Recusa vínculo Asaas, assinatura não ativa/vencida ou já vinculada e perfil que não seja `super_admin`. Migration 0092 e teste pgTAP são somente locais; há registro de 27/27 no ensaio parcial com grants exclusivos de teste (ver supabase/tests/README.md). A cadeia integral e a corrida real d1/d2 não foram validadas; nenhuma configuração de flag remota foi feita nesta etapa. Nenhuma ativação remota é autorizada.
- Não aplicar migrations diretamente sem confirmar ambiente e ordem.
- O ambiente de produção e o Sandbox do Asaas não devem ser confundidos.
- Trava de ambiente Asaas no transporte comum (`asaasFetch` em `src/lib/asaas.ts`), cobrindo SaaS, verificação do webhook, saque real e marketplace: `ASAAS_API_URL` ausente/vazio = Sandbox; só aceita exatamente `https://api-sandbox.asaas.com/v3` ou `https://api.asaas.com/v3` (barra final opcional; comparação textual exata, sem `new URL()`, então recusa outro host, http, credenciais, porta — inclusive `:443` explícita —, query, fragmento, maiúsculas, `\`, segmentos `.`/`..` e outro caminho). O endpoint de Produção só é chamado quando `VERCEL_ENV=production` e `VERCEL_TARGET_ENV` está ausente ou é `production`; `NODE_ENV` não é usado. Recusa antes do `fetch`, com erro genérico sem URL/variável/chave; no webhook vira falha `retryable` (503). O guard `MARKETPLACE_PAYMENTS_MODE` usa a mesma validação exata (antes era substring `sandbox`). Implementado e testado só localmente; valores da Vercel e o vínculo chave↔conta Sandbox/Produção não verificados.
- Mudanças normais devem passar por preview/branch antes de `main`; correções de segurança urgentes são exceção controlada.
