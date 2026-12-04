-- 0095: o webhook de estorno só concilia por vínculo exato e confiável
-- (payment_id + provider_refund_id já gravado num pedido real). Não vincula ID
-- por conta própria -- nem pelo valor, nem por haver um único pedido aberto.
-- As buscas por ID ignoram os registros auxiliares de revisão criados pelo
-- webhook (system/settlement_exception), não os pedidos reais. ID vazio ou só
-- com espaços conta como ausente. Sem vínculo: registro de revisão idempotente,
-- sem tocar em pedidos, saldo ou lançamentos; se a chave já pertence a outro
-- registro, erro (a rota responde 5xx, nunca 200).
-- Dados fictícios; tudo numa transação revertida no fim. Só em Supabase local
-- descartável.
begin;
create extension if not exists pgtap with schema extensions;
grant usage on schema extensions to authenticated, service_role;
set local search_path = public, extensions;

select plan(41);

-- ---------------------------------------------------------------------------
-- Fixtures. Empresa A: e1..e5; empresa B: e6.
--   e1 pending sem id (webhook adiantado com o id que a 0094 vai gravar)
--   e2 pending sem id (webhook com id X diferente do Y que a 0094 vai gravar)
--   e3 pending sem id (DENIED com id desconhecido)
--   e4 manual_review real, vinculado a ref_m4
--   e5 failed real, sem id, com a chave que o webhook usaria para DENIED sem id
--   e6 (empresa B) processing ref_b6, com a chave que o webhook usaria para
--      ref_k5 no pagamento e5
-- ---------------------------------------------------------------------------
insert into public.companies (id, name) values
  ('95000000-0000-4000-8000-00000000000a', 'pgTAP Exact A'),
  ('95000000-0000-4000-8000-00000000000b', 'pgTAP Exact B');
insert into public.vessels (id, company_id, name, type, official_capacity) values
  ('95000000-0000-4000-8000-0000000000fa', '95000000-0000-4000-8000-00000000000a', 'Escuna A', 'escuna', 50),
  ('95000000-0000-4000-8000-0000000000fb', '95000000-0000-4000-8000-00000000000b', 'Escuna B', 'escuna', 50);
insert into public.tours (id, company_id, name, slug, active) values
  ('95000000-0000-4000-8000-0000000000ea', '95000000-0000-4000-8000-00000000000a', 'Passeio A', 'pgtap-exact-a', true),
  ('95000000-0000-4000-8000-0000000000eb', '95000000-0000-4000-8000-00000000000b', 'Passeio B', 'pgtap-exact-b', true);
insert into public.departures (id, company_id, tour_id, vessel_id, departs_at, capacity, status) values
  ('95000000-0000-4000-8000-0000000000da', '95000000-0000-4000-8000-00000000000a',
   '95000000-0000-4000-8000-0000000000ea', '95000000-0000-4000-8000-0000000000fa', now() + interval '60 days', 40, 'agendada'),
  ('95000000-0000-4000-8000-0000000000db', '95000000-0000-4000-8000-00000000000b',
   '95000000-0000-4000-8000-0000000000eb', '95000000-0000-4000-8000-0000000000fb', now() + interval '60 days', 40, 'agendada');
insert into public.clients (id, company_id, name) values
  ('95000000-0000-4000-8000-0000000000ca', '95000000-0000-4000-8000-00000000000a', 'Cliente A'),
  ('95000000-0000-4000-8000-0000000000cb', '95000000-0000-4000-8000-00000000000b', 'Cliente B');
insert into public.reservations (id, company_id, departure_id, client_id, people_count, total_cents, status, source)
select ('95000000-0000-4000-8000-0000000001' || s)::uuid,
       case when s = 'e6' then '95000000-0000-4000-8000-00000000000b' else '95000000-0000-4000-8000-00000000000a' end::uuid,
       case when s = 'e6' then '95000000-0000-4000-8000-0000000000db' else '95000000-0000-4000-8000-0000000000da' end::uuid,
       case when s = 'e6' then '95000000-0000-4000-8000-0000000000cb' else '95000000-0000-4000-8000-0000000000ca' end::uuid,
       1, 15000, 'confirmada', 'manual'
  from unnest(array['e1', 'e2', 'e3', 'e4', 'e5', 'e6']) s;
insert into public.payments (id, company_id, reservation_id, status, amount_cents)
select ('95000000-0000-4000-8000-0000000002' || s)::uuid, r.company_id, r.id, 'paid', 15000
  from unnest(array['e1', 'e2', 'e3', 'e4', 'e5', 'e6']) s
  join public.reservations r on r.id = ('95000000-0000-4000-8000-0000000001' || s)::uuid;
insert into public.marketplace_refunds (id, company_id, reservation_id, payment_id, customer_refund_cents, operator_deduction_cents,
    platform_fee_adjustment_cents, deducted_from_bucket, status, reason_code, cancelled_by_type, provider_refund_id, idempotency_key)
select ('95000000-0000-4000-8000-0000000003' || v.s)::uuid, p.company_id, p.reservation_id, p.id, 15000, 13000, 2000, 'blocked',
       v.status, 'operator_cancellation', 'operator', v.provider_refund_id, v.k
  from (values ('e1', 'pending', null, 'pgtap-exact-e1'), ('e2', 'pending', null, 'pgtap-exact-e2'),
               ('e3', 'pending', null, 'pgtap-exact-e3'), ('e4', 'manual_review', 'ref_m4', 'pgtap-exact-e4'),
               ('e5', 'failed', null, 'unknown-refund-95000000-0000-4000-8000-0000000002e5-PAYMENT_REFUND_DENIED'),
               ('e6', 'processing', 'ref_b6', 'unknown-refund-95000000-0000-4000-8000-0000000002e5-ref_k5'))
       v(s, status, provider_refund_id, k)
  join public.payments p on p.id = ('95000000-0000-4000-8000-0000000002' || v.s)::uuid;
-- ledger como create_marketplace_refund_request deixaria: bloqueado e reservado
insert into public.marketplace_ledger_entries (company_id, entry_type, bucket, amount_cents, reference_type, reference_id, reservation_id)
select r.company_id, 'operator_blocked', 'blocked', 13000, 'payment', r.payment_id, r.reservation_id
  from public.marketplace_refunds r where r.id::text like '95000000-0000-4000-8000-0000000003%'
union all
select r.company_id, 'customer_refund_reserved', 'blocked', -13000, 'refund', r.id, r.reservation_id
  from public.marketplace_refunds r where r.id::text like '95000000-0000-4000-8000-0000000003%'
union all
select r.company_id, 'customer_refund_reserved', 'refund_pending', 13000, 'refund', r.id, r.reservation_id
  from public.marketplace_refunds r where r.id::text like '95000000-0000-4000-8000-0000000003%';

create temporary table snap (name text primary key, v text) on commit drop;
insert into snap
select 'refund_' || s, (select md5(t::text) from public.marketplace_refunds t where t.id = ('95000000-0000-4000-8000-0000000003' || s)::uuid)
  from unnest(array['e1', 'e2', 'e3', 'e4', 'e5', 'e6']) s
union all
select 'ledger_' || s, (select md5(string_agg(t::text, '|' order by t.id)) from public.marketplace_ledger_entries t
                         where t.reservation_id = ('95000000-0000-4000-8000-0000000001' || s)::uuid)
  from unnest(array['e1', 'e2', 'e3', 'e4', 'e5', 'e6']) s;
create temporary table ev (k text primary key, refund_id uuid, status text, action text) on commit drop;
grant select, insert on ev to service_role;

create function pg_temp.same(p_s text) returns boolean language sql as $$
  select (select md5(t::text) from public.marketplace_refunds t where t.id = ('95000000-0000-4000-8000-0000000003' || p_s)::uuid)
           = (select v from snap where name = 'refund_' || p_s)
     and (select md5(string_agg(t::text, '|' order by t.id)) from public.marketplace_ledger_entries t
           where t.reservation_id = ('95000000-0000-4000-8000-0000000001' || p_s)::uuid)
           = (select v from snap where name = 'ledger_' || p_s);
$$;
-- conferências e chamadas rodam como dono do banco (lê as tabelas sem RLS);
-- a chamada do e3 roda como service_role, o papel real do webhook.

-- ---------------------------------------------------------------------------
-- e1: webhook adiantado com o id certo (ref_y1), antes da 0094
-- ---------------------------------------------------------------------------
insert into ev select 'y1', * from public.reconcile_marketplace_refund_webhook_event('95000000-0000-4000-8000-0000000002e1', 'ref_y1', 'PAYMENT_REFUNDED', 15000);
select is((select status || '/' || action from ev where k = 'y1'), 'manual_review/manual_review_created',
  'e1: id sem vínculo com um único pedido aberto: revisão, não vincula');
select ok((select refund_id <> '95000000-0000-4000-8000-0000000003e1' from ev where k = 'y1'),
  'e1: a revisão é um registro auxiliar, não o pedido');
select ok(pg_temp.same('e1'), 'e1: pedido e lançamentos intactos após REFUNDED sem vínculo');
select is((select count(*)::int from public.marketplace_refunds r
            where r.id = (select refund_id from ev where k = 'y1')
              and r.payment_id = '95000000-0000-4000-8000-0000000002e1' and r.company_id = '95000000-0000-4000-8000-00000000000a'
              and r.provider_refund_id = 'ref_y1' and r.status = 'manual_review' and r.deducted_from_bucket is null
              and r.cancelled_by_type = 'system' and r.reason_code = 'settlement_exception'
              and r.idempotency_key = 'unknown-refund-95000000-0000-4000-8000-0000000002e1-ref_y1'),
  1, 'e1: registro de revisão salvo no pagamento e na empresa certos, sem bucket');
select results_eq(
  $$select refund_id, status, action from public.reconcile_marketplace_refund_webhook_event('95000000-0000-4000-8000-0000000002e1', 'ref_y1', 'PAYMENT_REFUNDED', 15000)$$,
  $$select refund_id, 'manual_review'::text, 'no_op'::text from ev where k = 'y1'$$,
  'e1: reenvio devolve o mesmo registro de revisão (idempotente)');
insert into ev select 'ip1', * from public.reconcile_marketplace_refund_webhook_event('95000000-0000-4000-8000-0000000002e1', 'ref_ip1', 'PAYMENT_REFUND_IN_PROGRESS', 15000);
insert into ev select 'pr1', * from public.reconcile_marketplace_refund_webhook_event('95000000-0000-4000-8000-0000000002e1', 'ref_pr1', 'PAYMENT_PARTIALLY_REFUNDED', 15000);
insert into ev select 'dn1', * from public.reconcile_marketplace_refund_webhook_event('95000000-0000-4000-8000-0000000002e1', 'ref_dn1', 'PAYMENT_REFUND_DENIED', null);
select is((select string_agg(action, ',' order by k) from ev where k in ('ip1', 'pr1', 'dn1')),
  'manual_review_created,manual_review_created,manual_review_created',
  'e1: IN_PROGRESS, PARTIALLY_REFUNDED e DENIED sem vínculo: revisão, sem vincular');
select ok(pg_temp.same('e1'), 'e1: pedido e lançamentos intactos após os quatro tipos de evento');

-- ID vazio ou só com espaços conta como ausente
insert into ev select 'empty', * from public.reconcile_marketplace_refund_webhook_event('95000000-0000-4000-8000-0000000002e1', '', 'PAYMENT_REFUNDED', 15000);
insert into ev select 'blank', * from public.reconcile_marketplace_refund_webhook_event('95000000-0000-4000-8000-0000000002e1', '   ', 'PAYMENT_REFUNDED', 15000);
select is((select action from ev where k = 'empty'), 'manual_review_created', 'ID vazio: revisão (tratado como ausente)');
select is((select refund_id from ev where k = 'blank'), (select refund_id from ev where k = 'empty'),
  'ID só com espaços: mesmo registro do ID vazio (mesma chave de evento sem ID)');
select is((select action from ev where k = 'blank'), 'no_op', 'ID só com espaços: reenvio idempotente');
select is((select count(*)::int from public.marketplace_refunds r
            where r.id = (select refund_id from ev where k = 'empty') and r.provider_refund_id is null
              and r.idempotency_key = 'unknown-refund-95000000-0000-4000-8000-0000000002e1-PAYMENT_REFUNDED'),
  1, 'ID vazio: revisão sem provider_refund_id, com a chave do evento sem ID');
select ok(pg_temp.same('e1'), 'e1: ID vazio/espaços não vinculam nem alteram o pedido');

-- a revisão de ref_y1 fica MAIS ANTIGA que o pedido (webhook antes da criação)
update public.marketplace_refunds set created_at = now() - interval '1 hour'
  where id = (select refund_id from ev where k = 'y1');
-- a 0094 grava o id devolvido pelo Asaas
select results_eq(
  $$select status, provider_refund_id from public.mark_marketplace_refund_processing('95000000-0000-4000-8000-0000000003e1', 'ref_y1')$$,
  $$values ('processing'::text, 'ref_y1'::text)$$,
  'e1: a 0094 vincula ref_y1 ao pedido (o webhook não tinha vinculado)');
select results_eq(
  $$select refund_id, status, action from public.reconcile_marketplace_refund_webhook_event('95000000-0000-4000-8000-0000000002e1', 'ref_y1', 'PAYMENT_REFUNDED', 15000)$$,
  $$values ('95000000-0000-4000-8000-0000000003e1'::uuid, 'completed'::text, 'completed'::text)$$,
  'e1: reenvio de ref_y1 conclui o pedido real, ignorando a revisão auxiliar mais antiga');
select results_eq(
  $$select refund_id, status, action from public.reconcile_marketplace_refund_webhook_event('95000000-0000-4000-8000-0000000002e1', 'ref_y1', 'PAYMENT_REFUNDED', 15000)$$,
  $$values ('95000000-0000-4000-8000-0000000003e1'::uuid, 'completed'::text, 'no_op'::text)$$,
  'e1: novo reenvio: no_op no pedido real');
select is((select count(*)::int from public.marketplace_ledger_entries
            where reference_id = '95000000-0000-4000-8000-0000000003e1' and entry_type = 'customer_refund_completed'),
  1, 'e1: exatamente um lançamento de conclusão');
select is((select status from public.marketplace_refunds where id = (select refund_id from ev where k = 'y1')),
  'completed', 'e1: alerta auxiliar de ref_y1 encerrado junto com a conclusão do pedido real');

-- ---------------------------------------------------------------------------
-- e2: webhook com id X (ref_x2) antes de a 0094 gravar Y (ref_y2)
-- ---------------------------------------------------------------------------
insert into ev select 'x2', * from public.reconcile_marketplace_refund_webhook_event('95000000-0000-4000-8000-0000000002e2', 'ref_x2', 'PAYMENT_REFUNDED', 15000);
select is((select status || '/' || action from ev where k = 'x2'), 'manual_review/manual_review_created',
  'e2: X com o valor exato e único pedido aberto: revisão, não conclui');
select ok(pg_temp.same('e2'), 'e2: pedido e lançamentos intactos após X');
select results_eq(
  $$select status, provider_refund_id from public.mark_marketplace_refund_processing('95000000-0000-4000-8000-0000000003e2', 'ref_y2')$$,
  $$values ('processing'::text, 'ref_y2'::text)$$,
  'e2: a 0094 grava Y normalmente (X não ocupou o pedido)');
select results_eq(
  $$select refund_id, status, action from public.reconcile_marketplace_refund_webhook_event('95000000-0000-4000-8000-0000000002e2', 'ref_x2', 'PAYMENT_REFUNDED', 15000)$$,
  $$select refund_id, 'manual_review'::text, 'no_op'::text from ev where k = 'x2'$$,
  'e2: reenvio de X depois da 0094: mesma revisão, sem tocar no pedido');
select results_eq(
  $$select refund_id, status, action from public.reconcile_marketplace_refund_webhook_event('95000000-0000-4000-8000-0000000002e2', 'ref_y2', 'PAYMENT_REFUNDED', 15000)$$,
  $$values ('95000000-0000-4000-8000-0000000003e2'::uuid, 'completed'::text, 'completed'::text)$$,
  'e2: Y conclui o pedido pelo vínculo exato');
select is((select count(*)::int from public.marketplace_ledger_entries
            where reference_id = '95000000-0000-4000-8000-0000000003e2' and entry_type like 'customer_refund_%' and entry_type <> 'customer_refund_reserved'),
  1, 'e2: um único lançamento de finalização (o de Y)');

-- ---------------------------------------------------------------------------
-- e3: DENIED com id desconhecido não falha o pedido nem devolve saldo
-- ---------------------------------------------------------------------------
set local role service_role;
set local request.jwt.claims to '{"role":"service_role"}';
insert into ev select 'x3', * from public.reconcile_marketplace_refund_webhook_event('95000000-0000-4000-8000-0000000002e3', 'ref_x3', 'PAYMENT_REFUND_DENIED', null);
reset role;
select is((select action from ev where k = 'x3'), 'manual_review_created', 'e3: DENIED sem vínculo: revisão');
select ok(pg_temp.same('e3'), 'e3: pedido continua pending e nenhum lançamento devolve saldo');

-- ---------------------------------------------------------------------------
-- e4: pedido REAL em manual_review continua sendo achado pelo id
-- ---------------------------------------------------------------------------
select results_eq(
  $$select refund_id, status, action from public.reconcile_marketplace_refund_webhook_event('95000000-0000-4000-8000-0000000002e4', 'ref_m4', 'PAYMENT_REFUNDED', 15000)$$,
  $$values ('95000000-0000-4000-8000-0000000003e4'::uuid, 'manual_review'::text, 'no_op'::text)$$,
  'e4: busca por id não ignora pedido real em manual_review');
select is((select count(*)::int from public.marketplace_refunds
            where payment_id = '95000000-0000-4000-8000-0000000002e4' and cancelled_by_type = 'system'),
  0, 'e4: nenhum registro auxiliar criado');
select ok(pg_temp.same('e4'), 'e4: pedido e lançamentos intactos');

-- ---------------------------------------------------------------------------
-- e5/e6: chave de revisão já ocupada por outro registro -> erro, nunca sucesso
-- ---------------------------------------------------------------------------
select throws_ok(
  $$select * from public.reconcile_marketplace_refund_webhook_event('95000000-0000-4000-8000-0000000002e5', 'ref_k5', 'PAYMENT_REFUNDED', 15000)$$,
  'P0001'::char(5), 'REFUND_REVIEW_KEY_CONFLICT',
  'chave ocupada por pedido de OUTRA empresa: erro, não devolve o registro alheio');
select throws_ok(
  $$select * from public.reconcile_marketplace_refund_webhook_event('95000000-0000-4000-8000-0000000002e5', null, 'PAYMENT_REFUND_DENIED', null)$$,
  'P0001'::char(5), 'REFUND_REVIEW_KEY_CONFLICT',
  'chave ocupada por pedido real do mesmo pagamento: erro, não conta como revisão salva');
select throws_ok(
  $$select * from public.reconcile_marketplace_refund_webhook_event('95000000-0000-4000-8000-0000000002e5', '  ', 'PAYMENT_REFUND_DENIED', null)$$,
  'P0001'::char(5), 'REFUND_REVIEW_KEY_CONFLICT',
  'ID só com espaços cai na mesma chave do evento sem ID (mesmo conflito)');
select ok(pg_temp.same('e5') and pg_temp.same('e6'), 'e5/e6: pedidos e lançamentos intactos após os conflitos');
select is((select count(*)::int from public.marketplace_refunds
            where payment_id = '95000000-0000-4000-8000-0000000002e5' and cancelled_by_type = 'system'),
  0, 'e5: nenhum registro auxiliar parcial');

-- ---------------------------------------------------------------------------
-- vínculo só no pagamento correspondente
-- ---------------------------------------------------------------------------
insert into ev select 'b6', * from public.reconcile_marketplace_refund_webhook_event('95000000-0000-4000-8000-0000000002e5', 'ref_b6', 'PAYMENT_REFUNDED', 15000);
select is((select action from ev where k = 'b6'), 'manual_review_created',
  'id vinculado a pedido de outro pagamento/empresa: não concilia, revisão no pagamento do evento');
select is((select payment_id from public.marketplace_refunds where id = (select refund_id from ev where k = 'b6')),
  '95000000-0000-4000-8000-0000000002e5'::uuid, 'revisão de ref_b6 gravada no pagamento do evento');
select ok(pg_temp.same('e6'), 'e6: pedido da empresa B intacto');

-- ---------------------------------------------------------------------------
-- Catálogo
-- ---------------------------------------------------------------------------
select ok(
  (select prosecdef and proconfig @> array['search_path=public'] from pg_proc
    where oid = 'public.reconcile_marketplace_refund_webhook_event(uuid,text,text,int)'::regprocedure),
  'reconcile: SECURITY DEFINER com search_path fixo');
select ok(
  has_function_privilege('service_role', 'public.reconcile_marketplace_refund_webhook_event(uuid,text,text,int)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.reconcile_marketplace_refund_webhook_event(uuid,text,text,int)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.reconcile_marketplace_refund_webhook_event(uuid,text,text,int)', 'EXECUTE'),
  'reconcile: EXECUTE só para service_role');
select ok(
  (select obj_description('public.reconcile_marketplace_refund_webhook_event(uuid,text,text,int)'::regprocedure, 'pg_proc') like '%0095%'),
  'reconcile: comentário registra a regra da 0095');

select is((select count(*)::int from public.marketplace_ledger_entries l
            join public.marketplace_refunds r on r.id = l.reference_id
            where l.reference_type = 'refund' and r.cancelled_by_type = 'system'),
  0, 'nenhum lançamento aponta para registro auxiliar de revisão');
select is((select count(*)::int from public.marketplace_refunds
            where cancelled_by_type = 'system' and payment_id::text like '95000000-%' and deducted_from_bucket is not null),
  0, 'registros auxiliares nunca têm bucket (não mexem em saldo)');

select * from finish();
rollback;
