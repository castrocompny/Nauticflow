-- 0094: mark_marketplace_refund_processing (chamada por
-- src/app/(app)/reservas/[id]/refund-provider-actions.ts depois do POST de
-- estorno no provider). A versão da 0062 falhava em toda chamada com
-- "column reference \"id\" is ambiguous" (parâmetros OUT id/status/
-- provider_refund_id x colunas sem qualificar). A 0094 qualifica as colunas e
-- restaura a regra registrada da 0088 (perdida): id divergente só leva pedido
-- EM ABERTO a manual_review; pedido finalizado devolve o estado real.
-- Dados fictícios; tudo numa transação revertida no fim. Roda só em Supabase
-- local descartável.
begin;
create extension if not exists pgtap with schema extensions;
grant usage on schema extensions to authenticated, service_role;
set local search_path = public, extensions;

select plan(24);

-- ---------------------------------------------------------------------------
-- Fixtures: uma empresa, cinco pedidos de estorno em estados diferentes
--   r1 pending sem id   r2 processing ref_2   r3 completed ref_3
--   r4 failed ref_4     r5 manual_review sem id
-- ---------------------------------------------------------------------------
insert into public.companies (id, name) values ('94000000-0000-4000-8000-00000000000a', 'pgTAP Processing A');
insert into auth.users (id, email, aud, role) values
  ('94000000-0000-4000-8000-0000000000a1', 'processing-admin-a@local.test', 'authenticated', 'authenticated');
insert into public.profiles (id, company_id, role) values
  ('94000000-0000-4000-8000-0000000000a1', '94000000-0000-4000-8000-00000000000a', 'company_admin')
  on conflict (id) do update set company_id = excluded.company_id, role = excluded.role;
insert into public.vessels (id, company_id, name, type, official_capacity) values
  ('94000000-0000-4000-8000-0000000000fa', '94000000-0000-4000-8000-00000000000a', 'Escuna P', 'escuna', 50);
insert into public.tours (id, company_id, name, slug, active) values
  ('94000000-0000-4000-8000-0000000000ea', '94000000-0000-4000-8000-00000000000a', 'Passeio P', 'pgtap-processing-a', true);
insert into public.departures (id, company_id, tour_id, vessel_id, departs_at, capacity, status) values
  ('94000000-0000-4000-8000-0000000000da', '94000000-0000-4000-8000-00000000000a',
   '94000000-0000-4000-8000-0000000000ea', '94000000-0000-4000-8000-0000000000fa', now() + interval '60 days', 40, 'agendada');
insert into public.clients (id, company_id, name) values
  ('94000000-0000-4000-8000-0000000000ca', '94000000-0000-4000-8000-00000000000a', 'Cliente P');

insert into public.reservations (id, company_id, departure_id, client_id, people_count, total_cents, status, source)
select ('94000000-0000-4000-8000-0000000001' || s)::uuid, '94000000-0000-4000-8000-00000000000a',
       '94000000-0000-4000-8000-0000000000da', '94000000-0000-4000-8000-0000000000ca', 1, 15000, 'confirmada', 'manual'
  from unnest(array['a1', 'a2', 'a3', 'a4', 'a5']) s;
insert into public.payments (id, company_id, reservation_id, status, amount_cents)
select ('94000000-0000-4000-8000-0000000002' || s)::uuid, '94000000-0000-4000-8000-00000000000a',
       ('94000000-0000-4000-8000-0000000001' || s)::uuid, 'paid', 15000
  from unnest(array['a1', 'a2', 'a3', 'a4', 'a5']) s;
insert into public.marketplace_refunds (id, company_id, reservation_id, payment_id, customer_refund_cents, operator_deduction_cents,
    platform_fee_adjustment_cents, deducted_from_bucket, status, reason_code, cancelled_by_type, provider_refund_id, idempotency_key)
select ('94000000-0000-4000-8000-0000000003' || v.s)::uuid, '94000000-0000-4000-8000-00000000000a',
       ('94000000-0000-4000-8000-0000000001' || v.s)::uuid, ('94000000-0000-4000-8000-0000000002' || v.s)::uuid,
       15000, 13000, 2000, 'blocked', v.status, 'operator_cancellation', 'operator', v.provider_refund_id, 'pgtap-processing-' || v.s
  from (values ('a1', 'pending', null), ('a2', 'processing', 'ref_2'), ('a3', 'completed', 'ref_3'),
               ('a4', 'failed', 'ref_4'), ('a5', 'manual_review', null)) v(s, status, provider_refund_id);
insert into public.marketplace_ledger_entries (company_id, entry_type, bucket, amount_cents, reference_type, reference_id, reservation_id)
select r.company_id, 'customer_refund_reserved', 'refund_pending', 13000, 'refund', r.id, r.reservation_id
  from public.marketplace_refunds r where r.idempotency_key like 'pgtap-processing-%';

create temporary table snap (name text primary key, v text) on commit drop;
insert into snap values
  ('ledger', (select md5(string_agg(t::text, '|' order by t.id)) from public.marketplace_ledger_entries t)),
  ('refund_count', (select count(*)::text from public.marketplace_refunds)),
  ('r3', (select md5(t::text) from public.marketplace_refunds t where t.id = '94000000-0000-4000-8000-0000000003a3')),
  ('r4', (select md5(t::text) from public.marketplace_refunds t where t.id = '94000000-0000-4000-8000-0000000003a4')),
  ('r5', (select md5(t::text) from public.marketplace_refunds t where t.id = '94000000-0000-4000-8000-0000000003a5'));
grant select, insert on snap to service_role;

-- ---------------------------------------------------------------------------
-- Catálogo e grants (preservados da 0061/0062)
-- ---------------------------------------------------------------------------
select ok(
  (select prosecdef and proconfig @> array['search_path=public'] from pg_proc
    where oid = 'public.mark_marketplace_refund_processing(uuid,text)'::regprocedure),
  'SECURITY DEFINER, search_path=public');
select ok(
  has_function_privilege('service_role', 'public.mark_marketplace_refund_processing(uuid,text)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.mark_marketplace_refund_processing(uuid,text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.mark_marketplace_refund_processing(uuid,text)', 'EXECUTE'),
  'só service_role executa');

set local role authenticated;
set local request.jwt.claims to '{"sub":"94000000-0000-4000-8000-0000000000a1","role":"authenticated"}';
select throws_ok(
  $$select * from public.mark_marketplace_refund_processing('94000000-0000-4000-8000-0000000003a1', 'ref_forjado')$$,
  '42501', null, 'company_admin: sem permissão');
reset role;

-- ---------------------------------------------------------------------------
-- Chamadas como a server action (service_role)
-- ---------------------------------------------------------------------------
set local role service_role;
set local request.jwt.claims to '{"role":"service_role"}';

-- r1: grava o id e avança pending -> processing (antes: erro de ambiguidade)
select results_eq(
  $$select id, status, provider_refund_id from public.mark_marketplace_refund_processing('94000000-0000-4000-8000-0000000003a1', 'ref_1')$$,
  $$values ('94000000-0000-4000-8000-0000000003a1'::uuid, 'processing'::text, 'ref_1'::text)$$,
  'pending sem id: grava provider_refund_id e avança para processing, sem erro');
reset role;
insert into snap values ('r1_after_first', (select md5(t::text) from public.marketplace_refunds t where t.id = '94000000-0000-4000-8000-0000000003a1'));
set local role service_role;
set local request.jwt.claims to '{"role":"service_role"}';

-- r1: repetição com o mesmo id
select results_eq(
  $$select id, status, provider_refund_id from public.mark_marketplace_refund_processing('94000000-0000-4000-8000-0000000003a1', 'ref_1')$$,
  $$values ('94000000-0000-4000-8000-0000000003a1'::uuid, 'processing'::text, 'ref_1'::text)$$,
  'repetição com o mesmo id: devolve o mesmo estado');
select results_eq(
  $$select id, status, provider_refund_id from public.mark_marketplace_refund_processing('94000000-0000-4000-8000-0000000003a1', 'ref_1')$$,
  $$values ('94000000-0000-4000-8000-0000000003a1'::uuid, 'processing'::text, 'ref_1'::text)$$,
  'terceira chamada com o mesmo id: idem');

-- r2: em aberto com OUTRO id -> manual_review persistido, id antigo preservado
select results_eq(
  $$select id, status, provider_refund_id from public.mark_marketplace_refund_processing('94000000-0000-4000-8000-0000000003a2', 'ref_x')$$,
  $$values ('94000000-0000-4000-8000-0000000003a2'::uuid, 'manual_review'::text, 'ref_2'::text)$$,
  'processing com id divergente: manual_review, preserva o id antigo');

-- r3/r4: finalizados com OUTRO id -> estado real, sem regredir (regra 0088)
select results_eq(
  $$select id, status, provider_refund_id from public.mark_marketplace_refund_processing('94000000-0000-4000-8000-0000000003a3', 'ref_x')$$,
  $$values ('94000000-0000-4000-8000-0000000003a3'::uuid, 'completed'::text, 'ref_3'::text)$$,
  'completed com id divergente: devolve o estado real, não rebaixa');
select results_eq(
  $$select id, status, provider_refund_id from public.mark_marketplace_refund_processing('94000000-0000-4000-8000-0000000003a4', 'ref_x')$$,
  $$values ('94000000-0000-4000-8000-0000000003a4'::uuid, 'failed'::text, 'ref_4'::text)$$,
  'failed com id divergente: devolve o estado real, não rebaixa');
select results_eq(
  $$select id, status, provider_refund_id from public.mark_marketplace_refund_processing('94000000-0000-4000-8000-0000000003a3', 'ref_3')$$,
  $$values ('94000000-0000-4000-8000-0000000003a3'::uuid, 'completed'::text, 'ref_3'::text)$$,
  'completed com o mesmo id: devolve o estado real');

-- recusas
select throws_ok(
  $$select * from public.mark_marketplace_refund_processing('94000000-0000-4000-8000-0000000003a5', 'ref_5')$$,
  'P0001'::char(5), 'REFUND_NOT_PENDING', 'manual_review sem id: recusa, sem avançar');
select throws_ok(
  $$select * from public.mark_marketplace_refund_processing('94000000-0000-4000-8000-0000000003a1', null)$$,
  'P0001'::char(5), 'INVALID_PROVIDER_REFUND_ID', 'id nulo: recusado');
select throws_ok(
  $$select * from public.mark_marketplace_refund_processing('94000000-0000-4000-8000-0000000003a1', '   ')$$,
  'P0001'::char(5), 'INVALID_PROVIDER_REFUND_ID', 'id só com espaços: recusado');
select throws_ok(
  $$select * from public.mark_marketplace_refund_processing('94000000-0000-4000-8000-0000000003ff', 'ref_z')$$,
  'P0001'::char(5), 'REFUND_NOT_FOUND', 'pedido inexistente: recusado');

reset role;

-- ---------------------------------------------------------------------------
-- Estado final: nenhum efeito duplicado ou colateral
-- ---------------------------------------------------------------------------
select ok(
  (select md5(t::text) from public.marketplace_refunds t where t.id = '94000000-0000-4000-8000-0000000003a1')
    = (select v from snap where name = 'r1_after_first'),
  'r1: repetições não alteram a linha (inclusive updated_at)');
select is((select status || '/' || provider_refund_id from public.marketplace_refunds where id = '94000000-0000-4000-8000-0000000003a1'),
  'processing/ref_1', 'r1: processing com o id do provider');
select is((select status || '/' || provider_refund_id from public.marketplace_refunds where id = '94000000-0000-4000-8000-0000000003a2'),
  'manual_review/ref_2', 'r2: manual_review persistido, id antigo intacto');
select ok(
  (select md5(t::text) from public.marketplace_refunds t where t.id = '94000000-0000-4000-8000-0000000003a3')
    = (select v from snap where name = 'r3'),
  'r3: pedido completed intacto');
select ok(
  (select md5(t::text) from public.marketplace_refunds t where t.id = '94000000-0000-4000-8000-0000000003a4')
    = (select v from snap where name = 'r4'),
  'r4: pedido failed intacto');
select ok(
  (select md5(t::text) from public.marketplace_refunds t where t.id = '94000000-0000-4000-8000-0000000003a5')
    = (select v from snap where name = 'r5'),
  'r5: pedido manual_review intacto após a recusa');
select is((select count(*)::text from public.marketplace_refunds), (select v from snap where name = 'refund_count'),
  'nenhuma linha de estorno criada');
select is((select count(*)::int from public.marketplace_refunds where provider_refund_id = 'ref_1'),
  1, 'ref_1 vinculado a um único pedido');
select ok(
  (select md5(string_agg(t::text, '|' order by t.id)) from public.marketplace_ledger_entries t) = (select v from snap where name = 'ledger'),
  'ledger intacto: a função não lança nada');
select is((select count(*)::int from public.marketplace_refunds where provider_refund_id = 'ref_x'),
  0, 'id divergente nunca sobrescreve o id gravado');

select * from finish();
rollback;
