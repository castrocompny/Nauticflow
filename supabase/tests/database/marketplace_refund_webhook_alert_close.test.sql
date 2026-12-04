-- 0095 (achado 1): quando o pedido real é conciliado com resultado final
-- (completed/failed) por vínculo exato, a mesma transação encerra só os
-- alertas auxiliares criados pelo webhook (system/settlement_exception, ainda
-- em manual_review) da mesma empresa, do mesmo pagamento e do mesmo ID não
-- vazio -- com o mesmo estado final do pedido, sem apagar a linha e sem
-- lançamento. Outros alertas (sem ID, ID diferente, outro pagamento/empresa) e
-- pedidos reais em revisão continuam abertos e mantêm os bloqueios de saque
-- (0056: MANUAL_REVIEW_PENDING) e de liberação da reserva (0055: REFUND_PENDING).
-- As duas funções reais falham hoje com "column reference ... is ambiguous"
-- antes de chegar à checagem (defeito anterior, fora desta rodada); por isso
-- o teste avalia o MESMO predicado delas e confere no catálogo que ele está no
-- código em vigor.
-- Dados fictícios; tudo numa transação revertida no fim. Só em Supabase local
-- descartável.
begin;
create extension if not exists pgtap with schema extensions;
grant usage on schema extensions to authenticated, service_role;
set local search_path = public, extensions;

select plan(113);

-- ---------------------------------------------------------------------------
-- Fixtures
--   C (c1): pedido real pending sem id + alerta do mesmo id -> REFUNDED final
--   D (d1, d2): pedido real d1 pending sem id; pedido real d3 em manual_review
--      com o MESMO id (d1); alertas: mesmo id em d1, id diferente em d1, sem id
--      em d1, mesmo id em d2 (outro pagamento)
--   E (e1): alerta do mesmo id -> DENIED final; alerta com o id de D em e1
--   F (f1): pedido real já completed com ref_f1 + alerta antigo aberto do mesmo
--      id (gravado antes da regra) -> reenvio
--   B (b1): valor divergente (pedido real vai a manual_review, não é final)
--   A (a1, a2, a3): PAYMENT_REFUND_IN_PROGRESS nunca encerra alerta -- antes
--      da finalização (a1) e atrasado, com pedido real já completed (a2) ou
--      failed (a3); depois, reenvio do evento final encerra, de forma idempotente
--   R (a4..ab): reenvio com pedido real já finalizado só encerra o alerta se o
--      evento for COMPATÍVEL: REFUNDED/PARTIALLY_REFUNDED com pedido completed e
--      valor igual ao esperado; DENIED com pedido failed e valor igual. Evento
--      contraditório, valor divergente ou ausente (o contrato do payload de
--      estorno do Asaas não está confirmado) não encerra nem mexe em nada.
-- ---------------------------------------------------------------------------
insert into public.companies (id, name)
select ('96000000-0000-4000-8000-00000000000' || c)::uuid, 'pgTAP Alert ' || c
  from unnest(array['a', 'b', 'c', 'd', 'e', 'f']) c;

insert into public.vessels (id, company_id, name, type, official_capacity)
select ('96000000-0000-4000-8000-0000000000f' || c)::uuid, ('96000000-0000-4000-8000-00000000000' || c)::uuid, 'Escuna ' || c, 'escuna', 50
  from unnest(array['a', 'b', 'c', 'd', 'e', 'f']) c;
insert into public.tours (id, company_id, name, slug, active)
select ('96000000-0000-4000-8000-0000000000e' || c)::uuid, ('96000000-0000-4000-8000-00000000000' || c)::uuid, 'Passeio ' || c, 'pgtap-alert-' || c, true
  from unnest(array['a', 'b', 'c', 'd', 'e', 'f']) c;
insert into public.departures (id, company_id, tour_id, vessel_id, departs_at, capacity, status)
select ('96000000-0000-4000-8000-0000000000d' || c)::uuid, ('96000000-0000-4000-8000-00000000000' || c)::uuid,
       ('96000000-0000-4000-8000-0000000000e' || c)::uuid, ('96000000-0000-4000-8000-0000000000f' || c)::uuid,
       now() + interval '60 days', 40, 'agendada'
  from unnest(array['a', 'b', 'c', 'd', 'e', 'f']) c;
insert into public.clients (id, company_id, name)
select ('96000000-0000-4000-8000-0000000000c' || c)::uuid, ('96000000-0000-4000-8000-00000000000' || c)::uuid, 'Cliente ' || c
  from unnest(array['a', 'b', 'c', 'd', 'e', 'f']) c;
-- reservas/pagamentos: o primeiro caractere do sufixo é a empresa
insert into public.reservations (id, company_id, departure_id, client_id, people_count, total_cents, status, source)
select ('96000000-0000-4000-8000-0000000001' || s)::uuid, ('96000000-0000-4000-8000-00000000000' || left(s, 1))::uuid,
       ('96000000-0000-4000-8000-0000000000d' || left(s, 1))::uuid, ('96000000-0000-4000-8000-0000000000c' || left(s, 1))::uuid,
       1, 15000, 'confirmada', 'manual'
  from unnest(array['a1', 'a2', 'a3', 'a4', 'a5', 'a6', 'a7', 'a8', 'a9', 'aa', 'ab', 'b1', 'c1', 'd1', 'd2', 'e1', 'f1']) s;
insert into public.payments (id, company_id, reservation_id, status, amount_cents)
select ('96000000-0000-4000-8000-0000000002' || s)::uuid, r.company_id, r.id, 'paid', 15000
  from unnest(array['a1', 'a2', 'a3', 'a4', 'a5', 'a6', 'a7', 'a8', 'a9', 'aa', 'ab', 'b1', 'c1', 'd1', 'd2', 'e1', 'f1']) s
  join public.reservations r on r.id = ('96000000-0000-4000-8000-0000000001' || s)::uuid;
-- pedidos reais (operator); d3 é o segundo pedido real do pagamento d1
insert into public.marketplace_refunds (id, company_id, reservation_id, payment_id, customer_refund_cents, operator_deduction_cents,
    platform_fee_adjustment_cents, deducted_from_bucket, status, reason_code, cancelled_by_type, provider_refund_id, idempotency_key)
select ('96000000-0000-4000-8000-0000000003' || v.s)::uuid, p.company_id, p.reservation_id, p.id, 15000, 13000, 2000, 'blocked',
       v.status, 'operator_cancellation', 'operator', v.provider_refund_id, 'pgtap-alert-' || v.s
  from (values ('b1', 'pending', null, 'b1'), ('c1', 'pending', null, 'c1'), ('d1', 'pending', null, 'd1'),
               ('e1', 'pending', null, 'e1'), ('f1', 'completed', 'ref_f1', 'f1'),
               ('a1', 'pending', null, 'a1'), ('a2', 'completed', 'ref_a2', 'a2'), ('a3', 'failed', 'ref_a3', 'a3'),
               ('a4', 'completed', 'ref_a4', 'a4'), ('a5', 'completed', 'ref_a5', 'a5'), ('a6', 'completed', 'ref_a6', 'a6'),
               ('a7', 'completed', 'ref_a7', 'a7'), ('a8', 'failed', 'ref_a8', 'a8'), ('a9', 'failed', 'ref_a9', 'a9'),
               ('aa', 'failed', 'ref_aa', 'aa'), ('ab', 'manual_review', 'ref_ab', 'ab'))
       v(s, status, provider_refund_id, pay)
  join public.payments p on p.id = ('96000000-0000-4000-8000-0000000002' || v.pay)::uuid;
insert into public.marketplace_ledger_entries (company_id, entry_type, bucket, amount_cents, reference_type, reference_id, reservation_id)
select r.company_id, 'customer_refund_reserved', 'blocked', -13000, 'refund', r.id, r.reservation_id
  from public.marketplace_refunds r where r.id::text like '96000000-0000-4000-8000-0000000003%' and r.status <> 'completed'
union all
select r.company_id, 'customer_refund_reserved', 'refund_pending', 13000, 'refund', r.id, r.reservation_id
  from public.marketplace_refunds r where r.id::text like '96000000-0000-4000-8000-0000000003%' and r.status <> 'completed';
-- alertas antigos de F, A2 e A3 (pedido real já finalizado), como a 0093/0095
-- sem encerramento deixariam
insert into public.marketplace_refunds (company_id, reservation_id, payment_id, customer_refund_cents, operator_deduction_cents,
    platform_fee_adjustment_cents, deducted_from_bucket, status, reason_code, cancelled_by_type, provider_refund_id, idempotency_key)
select p.company_id, p.reservation_id, p.id, 15000, 0, 0, null, 'manual_review', 'settlement_exception', 'system', 'ref_' || s,
       'unknown-refund-' || p.id::text || '-ref_' || s
  from unnest(array['f1', 'a2', 'a3', 'a4', 'a5', 'a6', 'a7', 'a8', 'a9', 'aa', 'ab']) s
  join public.payments p on p.id = ('96000000-0000-4000-8000-0000000002' || s)::uuid;

create temporary table al (k text primary key, id uuid, before jsonb) on commit drop;
create temporary table lc (k text primary key, n int) on commit drop;
grant select on al, lc to service_role;

-- predicados de bloqueio, copiados de request_marketplace_withdrawal (0056)
-- e release_marketplace_reservation_balance (0055)
create function pg_temp.withdraw_blocked(p_c text) returns boolean language sql as $$
  select exists (select 1 from public.marketplace_refunds r
                  where r.company_id = ('96000000-0000-4000-8000-00000000000' || p_c)::uuid and r.status = 'manual_review');
$$;
create function pg_temp.release_blocked(p_s text) returns boolean language sql as $$
  select exists (select 1 from public.marketplace_refunds r
                  where r.reservation_id = ('96000000-0000-4000-8000-0000000001' || p_s)::uuid
                    and r.status in ('pending', 'processing', 'manual_review'));
$$;
create function pg_temp.alert(p_pay text, p_key text) returns uuid language sql as $$
  select r.id from public.marketplace_refunds r
   where r.idempotency_key = 'unknown-refund-96000000-0000-4000-8000-0000000002' || p_pay || '-' || p_key;
$$;
create function pg_temp.ledger_n(p_s text) returns int language sql as $$
  select count(*)::int from public.marketplace_ledger_entries l
   where l.reservation_id = ('96000000-0000-4000-8000-0000000001' || p_s)::uuid;
$$;
create function pg_temp.kept(p_k text) returns boolean language sql as $$
  select (select to_jsonb(r) - 'status' - 'updated_at' from public.marketplace_refunds r where r.id = (select id from al where k = p_k))
       = (select before - 'status' - 'updated_at' from al where k = p_k);
$$;
create function pg_temp.st(p_k text) returns text language sql as $$
  select r.status from public.marketplace_refunds r where r.id = (select id from al where k = p_k);
$$;

-- alertas criados pelo próprio webhook (sem vínculo exato ainda)
do $$
begin
  perform public.reconcile_marketplace_refund_webhook_event('96000000-0000-4000-8000-0000000002c1', 'ref_c1', 'PAYMENT_REFUNDED', 15000);
  perform public.reconcile_marketplace_refund_webhook_event('96000000-0000-4000-8000-0000000002d1', 'ref_d1', 'PAYMENT_REFUNDED', 15000);
  perform public.reconcile_marketplace_refund_webhook_event('96000000-0000-4000-8000-0000000002d1', 'ref_dx', 'PAYMENT_REFUNDED', 15000);
  perform public.reconcile_marketplace_refund_webhook_event('96000000-0000-4000-8000-0000000002d1', null, 'PAYMENT_REFUND_IN_PROGRESS', 15000);
  perform public.reconcile_marketplace_refund_webhook_event('96000000-0000-4000-8000-0000000002d2', 'ref_d1', 'PAYMENT_REFUNDED', 15000);
  perform public.reconcile_marketplace_refund_webhook_event('96000000-0000-4000-8000-0000000002e1', 'ref_e1', 'PAYMENT_REFUND_DENIED', null);
  perform public.reconcile_marketplace_refund_webhook_event('96000000-0000-4000-8000-0000000002e1', 'ref_d1', 'PAYMENT_REFUNDED', 15000);
  perform public.reconcile_marketplace_refund_webhook_event('96000000-0000-4000-8000-0000000002b1', 'ref_b1', 'PAYMENT_REFUNDED', 15000);
  perform public.reconcile_marketplace_refund_webhook_event('96000000-0000-4000-8000-0000000002a1', 'ref_a1', 'PAYMENT_REFUNDED', 15000);
end
$$;
-- d3: segundo pedido REAL do pagamento d1, em revisão, com o mesmo id ref_d1
-- (inserido depois dos alertas; id maior que d1, então d1 é o vínculo exato)
insert into public.marketplace_refunds (id, company_id, reservation_id, payment_id, customer_refund_cents, operator_deduction_cents,
    platform_fee_adjustment_cents, deducted_from_bucket, status, reason_code, cancelled_by_type, provider_refund_id, idempotency_key)
select '96000000-0000-4000-8000-0000000003d3', p.company_id, p.reservation_id, p.id, 15000, 13000, 2000, 'blocked',
       'manual_review', 'operator_cancellation', 'operator', 'ref_d1', 'pgtap-alert-d3'
  from public.payments p where p.id = '96000000-0000-4000-8000-0000000002d1';
insert into al
select v.k, pg_temp.alert(v.pay, v.key), null
  from (values ('c1', 'c1', 'ref_c1'), ('d1', 'd1', 'ref_d1'), ('d1x', 'd1', 'ref_dx'), ('d1n', 'd1', 'PAYMENT_REFUND_IN_PROGRESS'),
               ('d2', 'd2', 'ref_d1'), ('e1', 'e1', 'ref_e1'), ('e1d', 'e1', 'ref_d1'), ('b1', 'b1', 'ref_b1'), ('f1', 'f1', 'ref_f1'),
               ('a1', 'a1', 'ref_a1'), ('a2', 'a2', 'ref_a2'), ('a3', 'a3', 'ref_a3'),
               ('a4', 'a4', 'ref_a4'), ('a5', 'a5', 'ref_a5'), ('a6', 'a6', 'ref_a6'), ('a7', 'a7', 'ref_a7'),
               ('a8', 'a8', 'ref_a8'), ('a9', 'a9', 'ref_a9'), ('aa', 'aa', 'ref_aa'), ('ab', 'ab', 'ref_ab'))
       v(k, pay, key);
update al set before = (select to_jsonb(r) from public.marketplace_refunds r where r.id = al.id);
select is((select count(*)::int from al where id is not null and before is not null), 20, 'fixture: 20 alertas abertos, um por caso');

-- os predicados copiados estão no código das funções em vigor
select ok(
  (select prosrc from pg_proc where oid = 'public.request_marketplace_withdrawal(int,text)'::regprocedure)
    like '%where mr.company_id = v_company_id and mr.status = ''manual_review''%',
  'saque (0056, qualificado na 0096): bloqueio por qualquer refund manual_review da empresa');
select ok(
  (select prosrc from pg_proc where oid = 'public.release_marketplace_reservation_balance(uuid)'::regprocedure)
    like '%where mr.reservation_id = p_reservation_id and mr.status in (''pending'', ''processing'', ''manual_review'')%',
  'liberação (0055, qualificado na 0096): bloqueio por refund pending/processing/manual_review da reserva');

-- bloqueios ANTES da conciliação final
select ok(pg_temp.withdraw_blocked('c'), 'C antes: alerta aberto bloqueia saque');
select ok(pg_temp.release_blocked('c1'), 'C antes: alerta aberto bloqueia a liberação da reserva');

-- a 0094 grava os ids devolvidos pelo Asaas
do $$
begin
  perform public.mark_marketplace_refund_processing(('96000000-0000-4000-8000-0000000003' || s)::uuid, 'ref_' || s)
     from unnest(array['a1', 'b1', 'c1', 'd1', 'e1']) s;
end
$$;
insert into lc select s, pg_temp.ledger_n(s) from unnest(array['a1', 'a2', 'a3', 'a4', 'a5', 'a6', 'a7', 'a8', 'a9', 'aa', 'ab', 'b1', 'c1', 'd1', 'd2', 'e1', 'f1']) s;
-- pedidos reais de A depois do vínculo da 0094 (a1 processing; a2/a3 finalizados)
create temporary table ro (k text primary key, v jsonb) on commit drop;
insert into ro select s, (select to_jsonb(r) from public.marketplace_refunds r where r.id = ('96000000-0000-4000-8000-0000000003' || s)::uuid)
  from unnest(array['a1', 'a2', 'a3', 'a4', 'a5', 'a6', 'a7', 'a8', 'a9', 'aa', 'ab']) s;
create function pg_temp.real_kept(p_s text) returns boolean language sql as $$
  select (select to_jsonb(r) from public.marketplace_refunds r where r.id = ('96000000-0000-4000-8000-0000000003' || p_s)::uuid)
       = (select v from ro where k = p_s);
$$;
create function pg_temp.alert_row(p_k text) returns jsonb language sql as $$
  select to_jsonb(r) from public.marketplace_refunds r where r.id = (select id from al where k = p_k);
$$;
create temporary table ac (k text primary key, v jsonb) on commit drop;

-- ---------------------------------------------------------------------------
-- C: REFUNDED final encerra o alerta do mesmo id
-- ---------------------------------------------------------------------------
set local role service_role;
set local request.jwt.claims to '{"role":"service_role"}';
select results_eq(
  $$select refund_id, status, action from public.reconcile_marketplace_refund_webhook_event('96000000-0000-4000-8000-0000000002c1', 'ref_c1', 'PAYMENT_REFUNDED', 15000)$$,
  $$values ('96000000-0000-4000-8000-0000000003c1'::uuid, 'completed'::text, 'completed'::text)$$,
  'C: REFUNDED conclui o pedido real pelo vínculo exato (como service_role)');
reset role;
select is(pg_temp.st('c1'), 'completed', 'C: alerta do mesmo id encerrado com o estado final do pedido');
select ok(pg_temp.kept('c1'), 'C: histórico do alerta preservado (só status/updated_at mudam)');
select is(pg_temp.ledger_n('c1') - (select n from lc where k = 'c1'), 1, 'C: só o lançamento de conclusão do pedido real');
select is((select count(*)::int from public.marketplace_ledger_entries where reference_id = (select id from al where k = 'c1')),
  0, 'C: nenhum lançamento aponta para o alerta');
select ok(not pg_temp.withdraw_blocked('c'), 'C depois: nenhum refund em revisão na empresa -- saque não é bloqueado');
select ok(not pg_temp.release_blocked('c1'), 'C depois: liberação da reserva não é mais barrada');
set local role service_role;
set local request.jwt.claims to '{"role":"service_role"}';

-- reenvio depois de o pedido real já estar finalizado
select results_eq(
  $$select refund_id, status, action from public.reconcile_marketplace_refund_webhook_event('96000000-0000-4000-8000-0000000002c1', 'ref_c1', 'PAYMENT_REFUNDED', 15000)$$,
  $$values ('96000000-0000-4000-8000-0000000003c1'::uuid, 'completed'::text, 'no_op'::text)$$,
  'C: reenvio após finalizado: no_op no pedido real');
select results_eq(
  $$select refund_id, status, action from public.reconcile_marketplace_refund_webhook_event('96000000-0000-4000-8000-0000000002c1', 'ref_c1', 'PAYMENT_REFUND_DENIED', null)$$,
  $$values ('96000000-0000-4000-8000-0000000003c1'::uuid, 'completed'::text, 'no_op'::text)$$,
  'C: DENIED atrasado após finalizado: no_op, não reabre nem muda o alerta');
reset role;
select is(pg_temp.st('c1'), 'completed', 'C: alerta continua encerrado após os reenvios');
select is(pg_temp.ledger_n('c1') - (select n from lc where k = 'c1'), 1, 'C: reenvios não geram lançamentos');

-- ---------------------------------------------------------------------------
-- D: só o alerta do mesmo id, mesmo pagamento e mesma empresa é encerrado
-- ---------------------------------------------------------------------------
select results_eq(
  $$select refund_id, status, action from public.reconcile_marketplace_refund_webhook_event('96000000-0000-4000-8000-0000000002d1', 'ref_d1', 'PAYMENT_REFUNDED', 15000)$$,
  $$values ('96000000-0000-4000-8000-0000000003d1'::uuid, 'completed'::text, 'completed'::text)$$,
  'D: REFUNDED conclui d1 (o pedido real mais antigo com o id)');
select is(pg_temp.st('d1'), 'completed', 'D: alerta do mesmo id e pagamento encerrado');
select ok(pg_temp.kept('d1'), 'D: histórico do alerta encerrado preservado');
select is(pg_temp.st('d1x'), 'manual_review', 'D: alerta com id diferente continua aberto');
select ok(pg_temp.kept('d1x'), 'D: alerta com id diferente intacto');
select is(pg_temp.st('d1n'), 'manual_review', 'D: alerta sem id continua aberto');
select ok(pg_temp.kept('d1n'), 'D: alerta sem id intacto');
select is(pg_temp.st('d2'), 'manual_review', 'D: alerta do mesmo id em OUTRO pagamento continua aberto');
select is(pg_temp.st('e1d'), 'manual_review', 'alerta do mesmo id em OUTRA empresa continua aberto');
select is((select status || '/' || provider_refund_id from public.marketplace_refunds where id = '96000000-0000-4000-8000-0000000003d3'),
  'manual_review/ref_d1', 'D: pedido real em revisão com o mesmo id não é encerrado');
select is(pg_temp.ledger_n('d1') - (select n from lc where k = 'd1'), 1, 'D: só o lançamento de conclusão do pedido real');
select ok(pg_temp.withdraw_blocked('d'), 'D depois: outras revisões abertas mantêm o bloqueio de saque');
select ok(pg_temp.release_blocked('d1'), 'D depois: outras revisões abertas da reserva mantêm o bloqueio de liberação');
select ok(pg_temp.release_blocked('d2'), 'D depois: o alerta do mesmo id em outro pagamento, sozinho, mantém o bloqueio da própria reserva');

-- ---------------------------------------------------------------------------
-- E: DENIED final encerra o alerta do mesmo id como failed
-- ---------------------------------------------------------------------------
select results_eq(
  $$select refund_id, status, action from public.reconcile_marketplace_refund_webhook_event('96000000-0000-4000-8000-0000000002e1', 'ref_e1', 'PAYMENT_REFUND_DENIED', null)$$,
  $$values ('96000000-0000-4000-8000-0000000003e1'::uuid, 'failed'::text, 'failed'::text)$$,
  'E: DENIED falha o pedido real pelo vínculo exato');
select is(pg_temp.st('e1'), 'failed', 'E: alerta do mesmo id encerrado como failed');
select ok(pg_temp.kept('e1'), 'E: histórico do alerta preservado');
select is(pg_temp.ledger_n('e1') - (select n from lc where k = 'e1'), 2, 'E: só o par customer_refund_failed do pedido real');

-- ---------------------------------------------------------------------------
-- F: reenvio de pedido já finalizado encerra alerta antigo do mesmo id
-- ---------------------------------------------------------------------------
select results_eq(
  $$select refund_id, status, action from public.reconcile_marketplace_refund_webhook_event('96000000-0000-4000-8000-0000000002f1', 'ref_f1', 'PAYMENT_REFUNDED', 15000)$$,
  $$values ('96000000-0000-4000-8000-0000000003f1'::uuid, 'completed'::text, 'no_op'::text)$$,
  'F: reenvio com pedido real já completed: no_op');
select is(pg_temp.st('f1'), 'completed', 'F: alerta antigo do mesmo id encerrado no reenvio');
select ok(pg_temp.kept('f1'), 'F: histórico do alerta antigo preservado');
select is(pg_temp.ledger_n('f1') - (select n from lc where k = 'f1'), 0, 'F: reenvio não gera lançamento');

-- ---------------------------------------------------------------------------
-- B: resultado NÃO final (valor divergente) não encerra o alerta
-- ---------------------------------------------------------------------------
select results_eq(
  $$select refund_id, status, action from public.reconcile_marketplace_refund_webhook_event('96000000-0000-4000-8000-0000000002b1', 'ref_b1', 'PAYMENT_REFUNDED', 14999)$$,
  $$values ('96000000-0000-4000-8000-0000000003b1'::uuid, 'manual_review'::text, 'manual_review_existing'::text)$$,
  'B: valor divergente leva o pedido real a manual_review');
select is(pg_temp.st('b1'), 'manual_review', 'B: alerta continua aberto (resultado não é final)');
select ok(pg_temp.kept('b1'), 'B: alerta intacto');

-- ---------------------------------------------------------------------------
-- A: PAYMENT_REFUND_IN_PROGRESS nunca encerra alerta; reenvio de evento final
--    com vínculo exato encerra, de forma idempotente
-- ---------------------------------------------------------------------------
-- a1: IN_PROGRESS ANTES da finalização (pedido real processing, vínculo exato)
select results_eq(
  $$select refund_id, status, action from public.reconcile_marketplace_refund_webhook_event('96000000-0000-4000-8000-0000000002a1', 'ref_a1', 'PAYMENT_REFUND_IN_PROGRESS', 15000)$$,
  $$values ('96000000-0000-4000-8000-0000000003a1'::uuid, 'processing'::text, 'processing'::text)$$,
  'A1: IN_PROGRESS antes da finalização: processing, sem finalizar');
select is(pg_temp.st('a1'), 'manual_review', 'A1: IN_PROGRESS antes da finalização não encerra o alerta');
select ok(pg_temp.kept('a1') and pg_temp.real_kept('a1'), 'A1: alerta e pedido real inalterados');
select is(pg_temp.ledger_n('a1') - (select n from lc where k = 'a1'), 0, 'A1: sem lançamento');

-- a2: IN_PROGRESS ATRASADO com pedido real já completed
select results_eq(
  $$select refund_id, status, action from public.reconcile_marketplace_refund_webhook_event('96000000-0000-4000-8000-0000000002a2', 'ref_a2', 'PAYMENT_REFUND_IN_PROGRESS', 15000)$$,
  $$values ('96000000-0000-4000-8000-0000000003a2'::uuid, 'completed'::text, 'no_op'::text)$$,
  'A2: IN_PROGRESS atrasado (pedido completed): no_op');
select is(pg_temp.st('a2'), 'manual_review', 'A2: IN_PROGRESS atrasado não encerra o alerta');
select ok(pg_temp.kept('a2') and pg_temp.real_kept('a2'), 'A2: IN_PROGRESS atrasado não altera alerta nem pedido real');
select is(pg_temp.ledger_n('a2') - (select n from lc where k = 'a2'), 0, 'A2: IN_PROGRESS atrasado sem lançamento');
-- reenvio do evento final (REFUNDED) com vínculo exato
select results_eq(
  $$select refund_id, status, action from public.reconcile_marketplace_refund_webhook_event('96000000-0000-4000-8000-0000000002a2', 'ref_a2', 'PAYMENT_REFUNDED', 15000)$$,
  $$values ('96000000-0000-4000-8000-0000000003a2'::uuid, 'completed'::text, 'no_op'::text)$$,
  'A2: reenvio do REFUNDED: no_op no pedido real');
select is(pg_temp.st('a2'), 'completed', 'A2: reenvio do evento final encerra o alerta com o estado do pedido');
select ok(pg_temp.kept('a2') and pg_temp.real_kept('a2'), 'A2: histórico do alerta e pedido real preservados');
insert into ac values ('a2', pg_temp.alert_row('a2'));
select results_eq(
  $$select refund_id, status, action from public.reconcile_marketplace_refund_webhook_event('96000000-0000-4000-8000-0000000002a2', 'ref_a2', 'PAYMENT_REFUNDED', 15000)$$,
  $$values ('96000000-0000-4000-8000-0000000003a2'::uuid, 'completed'::text, 'no_op'::text)$$,
  'A2: segundo reenvio do REFUNDED: no_op');
select results_eq(
  $$select refund_id, status, action from public.reconcile_marketplace_refund_webhook_event('96000000-0000-4000-8000-0000000002a2', 'ref_a2', 'PAYMENT_REFUND_IN_PROGRESS', 15000)$$,
  $$values ('96000000-0000-4000-8000-0000000003a2'::uuid, 'completed'::text, 'no_op'::text)$$,
  'A2: IN_PROGRESS depois do encerramento: no_op');
select ok(pg_temp.alert_row('a2') = (select v from ac where k = 'a2') and pg_temp.real_kept('a2'),
  'A2: reenvios seguintes não mudam o alerta encerrado nem o pedido (idempotente)');
select is(pg_temp.ledger_n('a2') - (select n from lc where k = 'a2'), 0, 'A2: nenhum lançamento em todos os reenvios');

-- a3: IN_PROGRESS ATRASADO com pedido real já failed; depois reenvio do DENIED
select results_eq(
  $$select refund_id, status, action from public.reconcile_marketplace_refund_webhook_event('96000000-0000-4000-8000-0000000002a3', 'ref_a3', 'PAYMENT_REFUND_IN_PROGRESS', 15000)$$,
  $$values ('96000000-0000-4000-8000-0000000003a3'::uuid, 'failed'::text, 'no_op'::text)$$,
  'A3: IN_PROGRESS atrasado (pedido failed): no_op');
select is(pg_temp.st('a3'), 'manual_review', 'A3: IN_PROGRESS atrasado não encerra o alerta');
select ok(pg_temp.kept('a3') and pg_temp.real_kept('a3'), 'A3: IN_PROGRESS atrasado não altera alerta nem pedido real');
select results_eq(
  $$select refund_id, status, action from public.reconcile_marketplace_refund_webhook_event('96000000-0000-4000-8000-0000000002a3', 'ref_a3', 'PAYMENT_REFUND_DENIED', 15000)$$,
  $$values ('96000000-0000-4000-8000-0000000003a3'::uuid, 'failed'::text, 'no_op'::text)$$,
  'A3: reenvio do DENIED com o valor esperado: no_op no pedido real');
select is(pg_temp.st('a3'), 'failed', 'A3: reenvio do evento final encerra o alerta como failed');
insert into ac values ('a3', pg_temp.alert_row('a3'));
select results_eq(
  $$select refund_id, status, action from public.reconcile_marketplace_refund_webhook_event('96000000-0000-4000-8000-0000000002a3', 'ref_a3', 'PAYMENT_REFUND_DENIED', 15000)$$,
  $$values ('96000000-0000-4000-8000-0000000003a3'::uuid, 'failed'::text, 'no_op'::text)$$,
  'A3: segundo reenvio do DENIED: no_op');
select ok(pg_temp.alert_row('a3') = (select v from ac where k = 'a3') and pg_temp.kept('a3') and pg_temp.real_kept('a3'),
  'A3: segundo reenvio não muda o alerta encerrado nem o pedido (idempotente)');
select is(pg_temp.ledger_n('a3') - (select n from lc where k = 'a3'), 0, 'A3: nenhum lançamento');

-- ---------------------------------------------------------------------------
-- R: reenvio com pedido real já finalizado -- só evento compatível encerra
-- ---------------------------------------------------------------------------
-- compatíveis
select results_eq(
  $$select refund_id, status, action from public.reconcile_marketplace_refund_webhook_event('96000000-0000-4000-8000-0000000002a4', 'ref_a4', 'PAYMENT_PARTIALLY_REFUNDED', 15000)$$,
  $$values ('96000000-0000-4000-8000-0000000003a4'::uuid, 'completed'::text, 'no_op'::text)$$,
  'R a4 completed + PARTIALLY_REFUNDED valor igual: no_op no pedido real');
select is(pg_temp.st('a4'), 'completed', 'R a4: PARTIALLY_REFUNDED compatível encerra o alerta como completed');
select ok(pg_temp.kept('a4') and pg_temp.real_kept('a4'), 'R a4: histórico do alerta e pedido real preservados');
select is(pg_temp.ledger_n('a4') - (select n from lc where k = 'a4'), 0, 'R a4: sem lançamento');
-- contraditórios ou não conferíveis: nada muda
select results_eq(
  $$select refund_id, status, action from public.reconcile_marketplace_refund_webhook_event('96000000-0000-4000-8000-0000000002a5', 'ref_a5', 'PAYMENT_REFUNDED', 14999)$$,
  $$values ('96000000-0000-4000-8000-0000000003a5'::uuid, 'completed'::text, 'no_op'::text)$$,
  'R a5 completed + REFUNDED valor divergente: no_op no pedido real');
select ok(pg_temp.alert_row('a5') = (select before from al where k = 'a5'), 'R a5 valor divergente: alerta continua aberto e intacto (linha inteira)');
select ok(pg_temp.real_kept('a5'), 'R a5 valor divergente: pedido real intacto');
select is(pg_temp.ledger_n('a5') - (select n from lc where k = 'a5'), 0, 'R a5 valor divergente: sem lançamento');
select results_eq(
  $$select refund_id, status, action from public.reconcile_marketplace_refund_webhook_event('96000000-0000-4000-8000-0000000002a6', 'ref_a6', 'PAYMENT_PARTIALLY_REFUNDED', null)$$,
  $$values ('96000000-0000-4000-8000-0000000003a6'::uuid, 'completed'::text, 'no_op'::text)$$,
  'R a6 completed + PARTIALLY_REFUNDED sem valor: no_op no pedido real');
select ok(pg_temp.alert_row('a6') = (select before from al where k = 'a6'), 'R a6 sem valor: alerta continua aberto e intacto (linha inteira)');
select ok(pg_temp.real_kept('a6'), 'R a6 sem valor: pedido real intacto');
select is(pg_temp.ledger_n('a6') - (select n from lc where k = 'a6'), 0, 'R a6 sem valor: sem lançamento');
select results_eq(
  $$select refund_id, status, action from public.reconcile_marketplace_refund_webhook_event('96000000-0000-4000-8000-0000000002a7', 'ref_a7', 'PAYMENT_REFUND_DENIED', 15000)$$,
  $$values ('96000000-0000-4000-8000-0000000003a7'::uuid, 'completed'::text, 'no_op'::text)$$,
  'R a7 completed + DENIED (contraditório): no_op no pedido real');
select ok(pg_temp.alert_row('a7') = (select before from al where k = 'a7'), 'R a7 DENIED sobre completed: alerta continua aberto e intacto (linha inteira)');
select ok(pg_temp.real_kept('a7'), 'R a7 DENIED sobre completed: pedido real intacto');
select is(pg_temp.ledger_n('a7') - (select n from lc where k = 'a7'), 0, 'R a7 DENIED sobre completed: sem lançamento');
select results_eq(
  $$select refund_id, status, action from public.reconcile_marketplace_refund_webhook_event('96000000-0000-4000-8000-0000000002a7', 'ref_a7', 'PAYMENT_REFUND_IN_PROGRESS', 15000)$$,
  $$values ('96000000-0000-4000-8000-0000000003a7'::uuid, 'completed'::text, 'no_op'::text)$$,
  'R a7 completed + IN_PROGRESS atrasado: no_op no pedido real');
select ok(pg_temp.alert_row('a7') = (select before from al where k = 'a7'), 'R a7 IN_PROGRESS atrasado: alerta continua aberto e intacto (linha inteira)');
select ok(pg_temp.real_kept('a7'), 'R a7 IN_PROGRESS atrasado: pedido real intacto');
select is(pg_temp.ledger_n('a7') - (select n from lc where k = 'a7'), 0, 'R a7 IN_PROGRESS atrasado: sem lançamento');
select results_eq(
  $$select refund_id, status, action from public.reconcile_marketplace_refund_webhook_event('96000000-0000-4000-8000-0000000002a8', 'ref_a8', 'PAYMENT_REFUNDED', 15000)$$,
  $$values ('96000000-0000-4000-8000-0000000003a8'::uuid, 'failed'::text, 'no_op'::text)$$,
  'R a8 failed + REFUNDED (contraditório): no_op no pedido real');
select ok(pg_temp.alert_row('a8') = (select before from al where k = 'a8'), 'R a8 REFUNDED sobre failed: alerta continua aberto e intacto (linha inteira)');
select ok(pg_temp.real_kept('a8'), 'R a8 REFUNDED sobre failed: pedido real intacto');
select is(pg_temp.ledger_n('a8') - (select n from lc where k = 'a8'), 0, 'R a8 REFUNDED sobre failed: sem lançamento');
select results_eq(
  $$select refund_id, status, action from public.reconcile_marketplace_refund_webhook_event('96000000-0000-4000-8000-0000000002a8', 'ref_a8', 'PAYMENT_PARTIALLY_REFUNDED', 15000)$$,
  $$values ('96000000-0000-4000-8000-0000000003a8'::uuid, 'failed'::text, 'no_op'::text)$$,
  'R a8 failed + PARTIALLY_REFUNDED (contraditório): no_op no pedido real');
select ok(pg_temp.alert_row('a8') = (select before from al where k = 'a8'), 'R a8 PARTIALLY_REFUNDED sobre failed: alerta continua aberto e intacto (linha inteira)');
select ok(pg_temp.real_kept('a8'), 'R a8 PARTIALLY_REFUNDED sobre failed: pedido real intacto');
select is(pg_temp.ledger_n('a8') - (select n from lc where k = 'a8'), 0, 'R a8 PARTIALLY_REFUNDED sobre failed: sem lançamento');
select results_eq(
  $$select refund_id, status, action from public.reconcile_marketplace_refund_webhook_event('96000000-0000-4000-8000-0000000002a9', 'ref_a9', 'PAYMENT_REFUND_DENIED', 14999)$$,
  $$values ('96000000-0000-4000-8000-0000000003a9'::uuid, 'failed'::text, 'no_op'::text)$$,
  'R a9 failed + DENIED valor divergente: no_op no pedido real');
select ok(pg_temp.alert_row('a9') = (select before from al where k = 'a9'), 'R a9 DENIED valor divergente: alerta continua aberto e intacto (linha inteira)');
select ok(pg_temp.real_kept('a9'), 'R a9 DENIED valor divergente: pedido real intacto');
select is(pg_temp.ledger_n('a9') - (select n from lc where k = 'a9'), 0, 'R a9 DENIED valor divergente: sem lançamento');
select results_eq(
  $$select refund_id, status, action from public.reconcile_marketplace_refund_webhook_event('96000000-0000-4000-8000-0000000002aa', 'ref_aa', 'PAYMENT_REFUND_DENIED', null)$$,
  $$values ('96000000-0000-4000-8000-0000000003aa'::uuid, 'failed'::text, 'no_op'::text)$$,
  'R aa failed + DENIED sem valor: no_op no pedido real');
select ok(pg_temp.alert_row('aa') = (select before from al where k = 'aa'), 'R aa DENIED sem valor (contrato não confirmado): alerta continua aberto e intacto (linha inteira)');
select ok(pg_temp.real_kept('aa'), 'R aa DENIED sem valor (contrato não confirmado): pedido real intacto');
select is(pg_temp.ledger_n('aa') - (select n from lc where k = 'aa'), 0, 'R aa DENIED sem valor (contrato não confirmado): sem lançamento');
select results_eq(
  $$select refund_id, status, action from public.reconcile_marketplace_refund_webhook_event('96000000-0000-4000-8000-0000000002aa', 'ref_aa', 'PAYMENT_REFUND_IN_PROGRESS', null)$$,
  $$values ('96000000-0000-4000-8000-0000000003aa'::uuid, 'failed'::text, 'no_op'::text)$$,
  'R aa failed + IN_PROGRESS atrasado: no_op no pedido real');
select ok(pg_temp.alert_row('aa') = (select before from al where k = 'aa'), 'R aa IN_PROGRESS atrasado: alerta continua aberto e intacto (linha inteira)');
select ok(pg_temp.real_kept('aa'), 'R aa IN_PROGRESS atrasado: pedido real intacto');
select is(pg_temp.ledger_n('aa') - (select n from lc where k = 'aa'), 0, 'R aa IN_PROGRESS atrasado: sem lançamento');
select results_eq(
  $$select refund_id, status, action from public.reconcile_marketplace_refund_webhook_event('96000000-0000-4000-8000-0000000002ab', 'ref_ab', 'PAYMENT_REFUNDED', 15000)$$,
  $$values ('96000000-0000-4000-8000-0000000003ab'::uuid, 'manual_review'::text, 'no_op'::text)$$,
  'R ab pedido real em manual_review + REFUNDED: no_op no pedido real');
select ok(pg_temp.alert_row('ab') = (select before from al where k = 'ab'), 'R ab pedido real em revisão: alerta continua aberto e intacto (linha inteira)');
select ok(pg_temp.real_kept('ab'), 'R ab pedido real em revisão: pedido real intacto');
select is(pg_temp.ledger_n('ab') - (select n from lc where k = 'ab'), 0, 'R ab pedido real em revisão: sem lançamento');
-- depois de eventos contraditórios, um evento compatível ainda encerra
select results_eq(
  $$select refund_id, status, action from public.reconcile_marketplace_refund_webhook_event('96000000-0000-4000-8000-0000000002a5', 'ref_a5', 'PAYMENT_REFUNDED', 15000)$$,
  $$values ('96000000-0000-4000-8000-0000000003a5'::uuid, 'completed'::text, 'no_op'::text)$$,
  'R a5 depois: REFUNDED valor igual: no_op no pedido real');
select is(pg_temp.st('a5'), 'completed', 'R a5 depois: evento compatível encerra o alerta');
select results_eq(
  $$select refund_id, status, action from public.reconcile_marketplace_refund_webhook_event('96000000-0000-4000-8000-0000000002a9', 'ref_a9', 'PAYMENT_REFUND_DENIED', 15000)$$,
  $$values ('96000000-0000-4000-8000-0000000003a9'::uuid, 'failed'::text, 'no_op'::text)$$,
  'R a9 depois: DENIED valor igual: no_op no pedido real');
select is(pg_temp.st('a9'), 'failed', 'R a9 depois: DENIED compatível encerra o alerta como failed');
select is((select sum(pg_temp.ledger_n(s) - (select n from lc where k = s))::int from unnest(array['a4', 'a5', 'a6', 'a7', 'a8', 'a9', 'aa', 'ab']) s), 0,
  'R: nenhum reenvio gerou lançamento');

select * from finish();
rollback;
