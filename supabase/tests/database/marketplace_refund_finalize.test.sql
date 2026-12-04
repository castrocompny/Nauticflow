-- 0093: finalização de estorno pelo webhook (reconcile_marketplace_refund_
-- webhook_event -> finalize_marketplace_refund_internal), sem sessão de
-- operador; complete_marketplace_refund_request fechada para todos os papéis.
-- Dados fictícios; tudo numa transação revertida no fim. Roda só em Supabase
-- local descartável.
begin;
create extension if not exists pgtap with schema extensions;
grant usage on schema extensions to authenticated, service_role;
set local search_path = public, extensions;

select plan(52);

-- ---------------------------------------------------------------------------
-- Fixtures: empresa A (6 pagamentos com pedido) e empresa B (1 pagamento)
-- ---------------------------------------------------------------------------
insert into public.companies (id, name) values
  ('93000000-0000-4000-8000-00000000000a', 'pgTAP Finalize A'),
  ('93000000-0000-4000-8000-00000000000b', 'pgTAP Finalize B');
insert into auth.users (id, email, aud, role) values
  ('93000000-0000-4000-8000-0000000000a1', 'finalize-admin-a@local.test', 'authenticated', 'authenticated'),
  ('93000000-0000-4000-8000-0000000000a2', 'finalize-super-a@local.test', 'authenticated', 'authenticated');
insert into public.profiles (id, company_id, role) values
  ('93000000-0000-4000-8000-0000000000a1', '93000000-0000-4000-8000-00000000000a', 'company_admin'),
  ('93000000-0000-4000-8000-0000000000a2', '93000000-0000-4000-8000-00000000000a', 'super_admin')
  on conflict (id) do update set company_id = excluded.company_id, role = excluded.role;

insert into public.vessels (id, company_id, name, type, official_capacity) values
  ('93000000-0000-4000-8000-0000000000fa', '93000000-0000-4000-8000-00000000000a', 'Escuna A', 'escuna', 50),
  ('93000000-0000-4000-8000-0000000000fb', '93000000-0000-4000-8000-00000000000b', 'Escuna B', 'escuna', 50);
insert into public.tours (id, company_id, name, slug, active) values
  ('93000000-0000-4000-8000-0000000000ea', '93000000-0000-4000-8000-00000000000a', 'Passeio A', 'pgtap-finalize-a', true),
  ('93000000-0000-4000-8000-0000000000eb', '93000000-0000-4000-8000-00000000000b', 'Passeio B', 'pgtap-finalize-b', true);
insert into public.departures (id, company_id, tour_id, vessel_id, departs_at, capacity, status) values
  ('93000000-0000-4000-8000-0000000000da', '93000000-0000-4000-8000-00000000000a',
   '93000000-0000-4000-8000-0000000000ea', '93000000-0000-4000-8000-0000000000fa', now() + interval '60 days', 40, 'agendada'),
  ('93000000-0000-4000-8000-0000000000db', '93000000-0000-4000-8000-00000000000b',
   '93000000-0000-4000-8000-0000000000eb', '93000000-0000-4000-8000-0000000000fb', now() + interval '60 days', 40, 'agendada');
insert into public.clients (id, company_id, name) values
  ('93000000-0000-4000-8000-0000000000ca', '93000000-0000-4000-8000-00000000000a', 'Cliente A'),
  ('93000000-0000-4000-8000-0000000000cb', '93000000-0000-4000-8000-00000000000b', 'Cliente B');

-- a1 e a3 começam pending já vinculados (como a 0094 deixa): desde a 0095 o
-- webhook não vincula ID por conta própria (ver marketplace_refund_webhook_exact).
-- reservas/pagamentos: 1 = concluído, 2 = negado, 3 = valor divergente,
-- 4 = provider_refund_id divergente, 5 = evento sem provider_refund_id com
-- outro pedido em aberto na mesma cobrança, 6 = dois pedidos abertos na
-- mesma cobrança (a6 vinculado a ref_a6, c6 sem ID); b = empresa B
insert into public.reservations (id, company_id, departure_id, client_id, people_count, total_cents, status, source)
select ('93000000-0000-4000-8000-0000000001' || s)::uuid,
       case when s = 'b1' then '93000000-0000-4000-8000-00000000000b' else '93000000-0000-4000-8000-00000000000a' end::uuid,
       case when s = 'b1' then '93000000-0000-4000-8000-0000000000db' else '93000000-0000-4000-8000-0000000000da' end::uuid,
       case when s = 'b1' then '93000000-0000-4000-8000-0000000000cb' else '93000000-0000-4000-8000-0000000000ca' end::uuid,
       1, 15000, 'confirmada', 'manual'
  from unnest(array['a1', 'a2', 'a3', 'a4', 'a5', 'a6', 'b1']) s;
insert into public.payments (id, company_id, reservation_id, status, amount_cents)
select ('93000000-0000-4000-8000-0000000002' || s)::uuid, r.company_id, r.id, 'paid', 15000
  from unnest(array['a1', 'a2', 'a3', 'a4', 'a5', 'a6', 'b1']) s
  join public.reservations r on r.id = ('93000000-0000-4000-8000-0000000001' || s)::uuid;
insert into public.marketplace_refunds (id, company_id, reservation_id, payment_id, customer_refund_cents, operator_deduction_cents,
    platform_fee_adjustment_cents, deducted_from_bucket, status, reason_code, cancelled_by_type, provider_refund_id, idempotency_key)
select ('93000000-0000-4000-8000-0000000003' || v.s)::uuid, p.company_id, p.reservation_id, p.id, 15000, 13000, 2000, 'blocked',
       v.status, 'operator_cancellation', 'operator', v.provider_refund_id, 'pgtap-finalize-' || v.s
  from (values ('a1', 'pending', 'ref_a1', 'a1'), ('a2', 'processing', 'ref_a2', 'a2'), ('a3', 'pending', 'ref_a3', 'a3'),
               ('a4', 'pending', 'ref_x', 'a4'), ('a5', 'pending', null, 'a5'),
               ('a6', 'processing', 'ref_a6', 'a6'), ('c6', 'pending', null, 'a6'),
               ('b1', 'processing', 'ref_b1', 'b1')) v(s, status, provider_refund_id, pay)
  join public.payments p on p.id = ('93000000-0000-4000-8000-0000000002' || v.pay)::uuid;
-- ledger como create_marketplace_refund_request deixaria: bloqueado e reservado
insert into public.marketplace_ledger_entries (company_id, entry_type, bucket, amount_cents, reference_type, reference_id, reservation_id)
select r.company_id, 'operator_blocked', 'blocked', 13000 * count(*)::int, 'payment', r.payment_id, r.reservation_id
  from public.marketplace_refunds r where r.idempotency_key like 'pgtap-finalize-%'
  group by r.company_id, r.payment_id, r.reservation_id
union all
select r.company_id, 'customer_refund_reserved', 'blocked', -13000, 'refund', r.id, r.reservation_id
  from public.marketplace_refunds r where r.idempotency_key like 'pgtap-finalize-%'
union all
select r.company_id, 'customer_refund_reserved', 'refund_pending', 13000, 'refund', r.id, r.reservation_id
  from public.marketplace_refunds r where r.idempotency_key like 'pgtap-finalize-%';

create temporary table snap (name text primary key, v text) on commit drop;
insert into snap values
  ('refunds', (select md5(string_agg(t::text, '|' order by t.id)) from public.marketplace_refunds t)),
  ('ledger', (select md5(string_agg(t::text, '|' order by t.id)) from public.marketplace_ledger_entries t)),
  ('refund_a5', (select md5(t::text) from public.marketplace_refunds t where t.id = '93000000-0000-4000-8000-0000000003a5')),
  ('ledger_a5', (select md5(string_agg(t::text, '|' order by t.id)) from public.marketplace_ledger_entries t
                  where t.reservation_id = '93000000-0000-4000-8000-0000000001a5')),
  ('refunds_a6', (select md5(string_agg(t::text, '|' order by t.id)) from public.marketplace_refunds t
                   where t.payment_id = '93000000-0000-4000-8000-0000000002a6')),
  ('refund_c6', (select md5(t::text) from public.marketplace_refunds t where t.id = '93000000-0000-4000-8000-0000000003c6')),
  ('ledger_a6', (select md5(string_agg(t::text, '|' order by t.id)) from public.marketplace_ledger_entries t
                  where t.reservation_id = '93000000-0000-4000-8000-0000000001a6')),
  ('ledger_c6', (select md5(string_agg(t::text, '|' order by t.id)) from public.marketplace_ledger_entries t
                  where t.reference_id = '93000000-0000-4000-8000-0000000003c6'));
grant select on snap to authenticated, service_role;
create temporary table ev (n int primary key, refund_id uuid, status text, action text) on commit drop;
grant select, insert on ev to service_role;

-- ---------------------------------------------------------------------------
-- Catálogo e grants
-- ---------------------------------------------------------------------------
select ok(
  (select prosecdef and proconfig @> array['search_path=public'] from pg_proc
    where oid = 'public.finalize_marketplace_refund_internal(uuid,boolean,text)'::regprocedure),
  'finalize_marketplace_refund_internal: SECURITY DEFINER, search_path=public');
select ok(
  not has_function_privilege('anon', 'public.finalize_marketplace_refund_internal(uuid,boolean,text)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.finalize_marketplace_refund_internal(uuid,boolean,text)', 'EXECUTE')
  and not has_function_privilege('service_role', 'public.finalize_marketplace_refund_internal(uuid,boolean,text)', 'EXECUTE'),
  'finalize interna: nenhum papel de API executa');
select ok(
  has_function_privilege('service_role', 'public.reconcile_marketplace_refund_webhook_event(uuid,text,text,int)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.reconcile_marketplace_refund_webhook_event(uuid,text,text,int)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.reconcile_marketplace_refund_webhook_event(uuid,text,text,int)', 'EXECUTE'),
  'reconcile: só service_role executa (grants da 0060 preservados)');
select ok(
  not has_function_privilege('anon', 'public.complete_marketplace_refund_request(uuid,boolean,text)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.complete_marketplace_refund_request(uuid,boolean,text)', 'EXECUTE')
  and not has_function_privilege('service_role', 'public.complete_marketplace_refund_request(uuid,boolean,text)', 'EXECUTE'),
  'complete_marketplace_refund_request: sem EXECUTE para nenhum papel');
select throws_ok(
  $$select * from public.complete_marketplace_refund_request('93000000-0000-4000-8000-0000000003a1', true, 'ref_forjado')$$,
  'P0001'::char(5), 'FORBIDDEN', 'complete: corpo sempre FORBIDDEN, mesmo para o owner');

-- ---------------------------------------------------------------------------
-- Operador não conclui estorno por conta própria
-- ---------------------------------------------------------------------------
set local role authenticated;
set local request.jwt.claims to '{"sub":"93000000-0000-4000-8000-0000000000a1","role":"authenticated"}';
select throws_ok(
  $$select * from public.complete_marketplace_refund_request('93000000-0000-4000-8000-0000000003a1', true, 'ref_forjado')$$,
  '42501', null, 'company_admin: sem permissão para concluir estorno');
select throws_ok(
  $$select * from public.finalize_marketplace_refund_internal('93000000-0000-4000-8000-0000000003a1', true, 'ref_forjado')$$,
  '42501', null, 'company_admin: sem permissão na finalize interna');
select throws_ok(
  $$select * from public.reconcile_marketplace_refund_webhook_event('93000000-0000-4000-8000-0000000002a1', 'ref_forjado', 'PAYMENT_REFUNDED', 15000)$$,
  '42501', null, 'company_admin: sem permissão no reconcile');
set local request.jwt.claims to '{"sub":"93000000-0000-4000-8000-0000000000a2","role":"authenticated"}';
select throws_ok(
  $$select * from public.complete_marketplace_refund_request('93000000-0000-4000-8000-0000000003a1', true, 'ref_forjado')$$,
  '42501', null, 'super_admin: sem permissão para concluir estorno');
reset role;
select ok(
  (select md5(string_agg(t::text, '|' order by t.id)) from public.marketplace_refunds t) = (select v from snap where name = 'refunds')
  and (select md5(string_agg(t::text, '|' order by t.id)) from public.marketplace_ledger_entries t) = (select v from snap where name = 'ledger'),
  'tentativas do operador não alteram pedidos nem ledger');

-- ---------------------------------------------------------------------------
-- Webhook (service_role, sem auth.uid())
-- ---------------------------------------------------------------------------
set local role service_role;
set local request.jwt.claims to '{"role":"service_role"}';

-- pedido a1: IN_PROGRESS -> REFUNDED -> replays
select results_eq(
  $$select refund_id, status, action from public.reconcile_marketplace_refund_webhook_event('93000000-0000-4000-8000-0000000002a1', 'ref_a1', 'PAYMENT_REFUND_IN_PROGRESS', 15000)$$,
  $$values ('93000000-0000-4000-8000-0000000003a1'::uuid, 'processing'::text, 'processing'::text)$$,
  'IN_PROGRESS: correlaciona pelo vínculo exato (ref_a1) e avança para processing');
select results_eq(
  $$select refund_id, status, action from public.reconcile_marketplace_refund_webhook_event('93000000-0000-4000-8000-0000000002a1', 'ref_a1', 'PAYMENT_REFUNDED', 15000)$$,
  $$values ('93000000-0000-4000-8000-0000000003a1'::uuid, 'completed'::text, 'completed'::text)$$,
  'REFUNDED pelo webhook conclui o estorno (antes falhava com SESSION_INVALID)');
select results_eq(
  $$select refund_id, status, action from public.reconcile_marketplace_refund_webhook_event('93000000-0000-4000-8000-0000000002a1', 'ref_a1', 'PAYMENT_REFUNDED', 15000)$$,
  $$values ('93000000-0000-4000-8000-0000000003a1'::uuid, 'completed'::text, 'no_op'::text)$$,
  'replay de REFUNDED: no_op');
select results_eq(
  $$select refund_id, status, action from public.reconcile_marketplace_refund_webhook_event('93000000-0000-4000-8000-0000000002a1', 'ref_a1', 'PAYMENT_REFUNDED', 999)$$,
  $$values ('93000000-0000-4000-8000-0000000003a1'::uuid, 'completed'::text, 'no_op'::text)$$,
  'replay com valor diferente em pedido concluído: no_op, não rebaixa para manual_review');
select results_eq(
  $$select refund_id, status, action from public.reconcile_marketplace_refund_webhook_event('93000000-0000-4000-8000-0000000002a1', 'ref_a1', 'PAYMENT_REFUND_DENIED', null)$$,
  $$values ('93000000-0000-4000-8000-0000000003a1'::uuid, 'completed'::text, 'no_op'::text)$$,
  'DENIED atrasado em pedido concluído: no_op, não devolve saldo');

-- pedido a2: DENIED
select results_eq(
  $$select refund_id, status, action from public.reconcile_marketplace_refund_webhook_event('93000000-0000-4000-8000-0000000002a2', 'ref_a2', 'PAYMENT_REFUND_DENIED', null)$$,
  $$values ('93000000-0000-4000-8000-0000000003a2'::uuid, 'failed'::text, 'failed'::text)$$,
  'DENIED pelo webhook marca failed');
select results_eq(
  $$select refund_id, status, action from public.reconcile_marketplace_refund_webhook_event('93000000-0000-4000-8000-0000000002a2', 'ref_a2', 'PAYMENT_REFUNDED', 15000)$$,
  $$values ('93000000-0000-4000-8000-0000000003a2'::uuid, 'failed'::text, 'no_op'::text)$$,
  'REFUNDED atrasado em pedido failed: no_op');

-- pedido a3: valor divergente
select results_eq(
  $$select refund_id, status, action from public.reconcile_marketplace_refund_webhook_event('93000000-0000-4000-8000-0000000002a3', 'ref_a3', 'PAYMENT_REFUNDED', 14999)$$,
  $$values ('93000000-0000-4000-8000-0000000003a3'::uuid, 'manual_review'::text, 'manual_review_existing'::text)$$,
  'valor divergente: manual_review, sem finalizar');
select results_eq(
  $$select refund_id, status, action from public.reconcile_marketplace_refund_webhook_event('93000000-0000-4000-8000-0000000002a3', 'ref_a3', 'PAYMENT_REFUNDED', 15000)$$,
  $$values ('93000000-0000-4000-8000-0000000003a3'::uuid, 'manual_review'::text, 'no_op'::text)$$,
  'pedido em manual_review não é finalizado por reenvio');

-- pedido a4: provider_refund_id divergente
select results_eq(
  $$select status, action from public.reconcile_marketplace_refund_webhook_event('93000000-0000-4000-8000-0000000002a4', 'ref_y', 'PAYMENT_REFUNDED', 15000)$$,
  $$values ('manual_review'::text, 'manual_review_created'::text)$$,
  'provider_refund_id divergente: não correlaciona, cria manual_review');
select results_eq(
  $$select status, action from public.reconcile_marketplace_refund_webhook_event('93000000-0000-4000-8000-0000000002a4', 'ref_y', 'PAYMENT_REFUNDED', 15000)$$,
  $$values ('manual_review'::text, 'no_op'::text)$$,
  'reenvio do evento divergente: reencontra a linha manual_review pelo provider_refund_id, no_op');

-- pedido a5 em aberto (sem provider_refund_id) + evento SEM provider_refund_id
-- com o valor exato do pedido: não correlaciona pelo valor, vira manual_review;
-- o reenvio reencontra a mesma linha e não duplica.
insert into ev select 1, * from public.reconcile_marketplace_refund_webhook_event('93000000-0000-4000-8000-0000000002a5', null, 'PAYMENT_REFUNDED', 15000);
insert into ev select 2, * from public.reconcile_marketplace_refund_webhook_event('93000000-0000-4000-8000-0000000002a5', null, 'PAYMENT_REFUNDED', 15000);
select results_eq(
  $$select status, action from ev where n = 1$$,
  $$values ('manual_review'::text, 'manual_review_created'::text)$$,
  'sem provider_refund_id: não finaliza o pedido aberto, cria manual_review');
select results_eq(
  $$select status, action from ev where n = 2$$,
  $$values ('manual_review'::text, 'no_op'::text)$$,
  'reenvio do evento sem provider_refund_id: no_op');
select ok(
  (select e1.refund_id = e2.refund_id and e1.refund_id <> '93000000-0000-4000-8000-0000000003a5'
     from ev e1, ev e2 where e1.n = 1 and e2.n = 2),
  'reenvio devolve a mesma linha manual_review, distinta do pedido em aberto');

-- cobrança a6: a6 aberto vinculado a ref_a6 e c6 aberto sem ID. Evento de um
-- terceiro estorno ref_b6 com o valor exato: c6 NÃO é o único aberto da
-- cobrança, então não associa -- manual_review, sem tocar em a6/c6 nem no ledger.
insert into ev select 3, * from public.reconcile_marketplace_refund_webhook_event('93000000-0000-4000-8000-0000000002a6', 'ref_b6', 'PAYMENT_REFUNDED', 15000);
insert into ev select 4, * from public.reconcile_marketplace_refund_webhook_event('93000000-0000-4000-8000-0000000002a6', 'ref_b6', 'PAYMENT_REFUND_DENIED', null);
select results_eq(
  $$select status, action from ev where n = 3$$,
  $$values ('manual_review'::text, 'manual_review_created'::text)$$,
  'ID sem vínculo exato e dois pedidos abertos: não associa, cria manual_review');
select results_eq(
  $$select status, action from ev where n = 4$$,
  $$values ('manual_review'::text, 'no_op'::text)$$,
  'DENIED do mesmo ID sem vínculo: reencontra a manual_review, no_op (não falha c6)');
select ok(
  (select e3.refund_id = e4.refund_id
          and e3.refund_id not in ('93000000-0000-4000-8000-0000000003a6', '93000000-0000-4000-8000-0000000003c6')
     from ev e3, ev e4 where e3.n = 3 and e4.n = 4),
  'manual_review de ref_b6 é linha própria, distinta de a6 e c6');
reset role; -- conferência de estado como owner (service_role não lê a tabela)
select ok(
  (select md5(string_agg(t::text, '|' order by t.id)) from public.marketplace_refunds t
    where t.payment_id = '93000000-0000-4000-8000-0000000002a6' and t.provider_refund_id is distinct from 'ref_b6')
    = (select v from snap where name = 'refunds_a6')
  and (select md5(string_agg(t::text, '|' order by t.id)) from public.marketplace_ledger_entries t
        where t.reservation_id = '93000000-0000-4000-8000-0000000001a6')
    = (select v from snap where name = 'ledger_a6'),
  'a6/c6: pedidos e ledger da cobrança intactos após ref_b6');
set local role service_role;
set local request.jwt.claims to '{"role":"service_role"}';
-- correspondência exata continua prioritária mesmo com outro pedido aberto
select results_eq(
  $$select refund_id, status, action from public.reconcile_marketplace_refund_webhook_event('93000000-0000-4000-8000-0000000002a6', 'ref_a6', 'PAYMENT_REFUNDED', 15000)$$,
  $$values ('93000000-0000-4000-8000-0000000003a6'::uuid, 'completed'::text, 'completed'::text)$$,
  'vínculo exato ref_a6 conclui a6 mesmo com c6 aberto na cobrança');

-- empresa B
select results_eq(
  $$select refund_id, status, action from public.reconcile_marketplace_refund_webhook_event('93000000-0000-4000-8000-0000000002b1', 'ref_b1', 'PAYMENT_REFUNDED', 15000)$$,
  $$values ('93000000-0000-4000-8000-0000000003b1'::uuid, 'completed'::text, 'completed'::text)$$,
  'empresa B: REFUNDED conclui o próprio pedido');

select throws_ok(
  $$select * from public.reconcile_marketplace_refund_webhook_event('93000000-0000-4000-8000-0000000002a1', 'ref_a1', 'PAYMENT_RECEIVED', 15000)$$,
  'P0001'::char(5), 'INVALID_REFUND_EVENT_TYPE', 'tipo de evento fora da lista: recusado');
select throws_ok(
  $$select * from public.reconcile_marketplace_refund_webhook_event('93000000-0000-4000-8000-0000000002ff', 'ref_a1', 'PAYMENT_REFUNDED', 15000)$$,
  'P0001'::char(5), 'PAYMENT_NOT_FOUND', 'pagamento inexistente: recusado');

reset role;

-- ---------------------------------------------------------------------------
-- Estado final
-- ---------------------------------------------------------------------------
select is((select status || '/' || provider_refund_id from public.marketplace_refunds where id = '93000000-0000-4000-8000-0000000003a1'),
  'completed/ref_a1', 'a1: completed com provider_refund_id do provider');
select is((select status || '/' || provider_refund_id from public.marketplace_refunds where id = '93000000-0000-4000-8000-0000000003a2'),
  'failed/ref_a2', 'a2: failed');
select is((select status from public.marketplace_refunds where id = '93000000-0000-4000-8000-0000000003a3'),
  'manual_review', 'a3: manual_review');
select is((select status || '/' || provider_refund_id from public.marketplace_refunds where id = '93000000-0000-4000-8000-0000000003a4'),
  'pending/ref_x', 'a4: pedido original intacto (status e provider_refund_id)');
select is((select count(*)::int from public.marketplace_refunds
            where payment_id = '93000000-0000-4000-8000-0000000002a4' and status = 'manual_review' and deducted_from_bucket is null),
  1, 'a4: exatamente uma linha manual_review, sem bucket (não mexe em saldo)');

select ok(
  (select md5(t::text) from public.marketplace_refunds t where t.id = '93000000-0000-4000-8000-0000000003a5')
    = (select v from snap where name = 'refund_a5'),
  'a5: pedido em aberto intacto (linha idêntica, inclusive updated_at)');
select is((select count(*)::int from public.marketplace_refunds
            where payment_id = '93000000-0000-4000-8000-0000000002a5' and status = 'manual_review'
              and deducted_from_bucket is null and provider_refund_id is null
              and idempotency_key = 'unknown-refund-93000000-0000-4000-8000-0000000002a5-PAYMENT_REFUNDED'),
  1, 'a5: exatamente uma linha manual_review, sem bucket e com chave sem o valor');
select ok(
  (select md5(string_agg(t::text, '|' order by t.id)) from public.marketplace_ledger_entries t
    where t.reservation_id = '93000000-0000-4000-8000-0000000001a5')
    = (select v from snap where name = 'ledger_a5'),
  'a5: ledger da reserva intacto (nenhum lançamento novo ou alterado)');

select ok(
  (select md5(t::text) from public.marketplace_refunds t where t.id = '93000000-0000-4000-8000-0000000003c6')
    = (select v from snap where name = 'refund_c6')
  and (select md5(string_agg(t::text, '|' order by t.id)) from public.marketplace_ledger_entries t
        where t.reference_id = '93000000-0000-4000-8000-0000000003c6')
    = (select v from snap where name = 'ledger_c6'),
  'c6: pedido e lançamentos intactos até o fim (sem ID vinculado, ainda pending)');
select is((select count(*)::int from public.marketplace_refunds
            where payment_id = '93000000-0000-4000-8000-0000000002a6' and status = 'manual_review'
              and provider_refund_id = 'ref_b6' and deducted_from_bucket is null),
  1, 'a6: exatamente uma linha manual_review para ref_b6, sem bucket');
select is((select count(*)::int from public.marketplace_ledger_entries
            where reference_id in (select id from public.marketplace_refunds where provider_refund_id = 'ref_b6')),
  0, 'manual_review de ref_b6: nenhum lançamento');
select results_eq(
  $$select entry_type, bucket, amount_cents from public.marketplace_ledger_entries
     where reference_id = '93000000-0000-4000-8000-0000000003a6' and entry_type <> 'customer_refund_reserved'$$,
  $$values ('customer_refund_completed'::text, 'refund_pending'::text, -13000)$$,
  'a6: conclusão pelo vínculo exato gera um único lançamento');

select results_eq(
  $$select entry_type, bucket, amount_cents from public.marketplace_ledger_entries
     where reference_id = '93000000-0000-4000-8000-0000000003a1' and entry_type <> 'customer_refund_reserved'$$,
  $$values ('customer_refund_completed'::text, 'refund_pending'::text, -13000)$$,
  'a1: um único lançamento customer_refund_completed, apesar dos replays');
select results_eq(
  $$select entry_type, bucket, amount_cents from public.marketplace_ledger_entries
     where reference_id = '93000000-0000-4000-8000-0000000003a2' and entry_type <> 'customer_refund_reserved'
     order by bucket$$,
  $$values ('customer_refund_failed'::text, 'blocked'::text, 13000), ('customer_refund_failed'::text, 'refund_pending'::text, -13000)$$,
  'a2: par customer_refund_failed devolve ao bucket de origem');
select is((select count(*)::int from public.marketplace_ledger_entries
            where reference_id in ('93000000-0000-4000-8000-0000000003a3', '93000000-0000-4000-8000-0000000003a4')
              and entry_type <> 'customer_refund_reserved'),
  0, 'a3/a4: nenhum lançamento de finalização');

select is((select coalesce(sum(amount_cents), 0)::int from public.marketplace_ledger_entries
            where company_id = '93000000-0000-4000-8000-00000000000a' and bucket = 'refund_pending'),
  52000, 'A: refund_pending só retém a3, a4, a5 e c6');
select is((select coalesce(sum(amount_cents), 0)::int from public.marketplace_ledger_entries
            where company_id = '93000000-0000-4000-8000-00000000000a' and bucket = 'blocked'),
  13000, 'A: blocked recebeu de volta só o valor de a2');
select is((select coalesce(sum(amount_cents), 0)::int from public.marketplace_ledger_entries
            where company_id = '93000000-0000-4000-8000-00000000000b' and bucket = 'refund_pending'),
  0, 'B: refund_pending zerado após a conclusão');
select is((select count(*)::int from public.marketplace_ledger_entries
            where reference_id = '93000000-0000-4000-8000-0000000003b1' and entry_type = 'customer_refund_completed'
              and company_id = '93000000-0000-4000-8000-00000000000b'),
  1, 'B: lançamento de conclusão gravado na empresa B');
select is((select count(*)::int from public.marketplace_ledger_entries l
            join public.marketplace_refunds r on r.id = l.reference_id
            where l.reference_type = 'refund' and l.company_id <> r.company_id),
  0, 'nenhum lançamento de estorno cruza empresas');

select * from finish();
rollback;
