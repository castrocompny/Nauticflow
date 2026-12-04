-- 0096: request_marketplace_withdrawal (0056) e
-- release_marketplace_reservation_balance (0055) chamadas DE VERDADE.
-- Antes da 0096 as duas falhavam sempre com "column reference ... is
-- ambiguous" (coluna não qualificada com o mesmo nome de uma coluna de saída
-- da função). Confere o fluxo permitido (saldo e lançamentos), os bloqueios
-- por estorno ainda em aberto/revisão, o isolamento por empresa e as
-- permissões. Dados fictícios; tudo numa transação revertida no fim. Só em
-- Supabase local descartável.
begin;
create extension if not exists pgtap with schema extensions;
grant usage on schema extensions to authenticated, service_role;
set local search_path = public, extensions;

select plan(41);

-- ---------------------------------------------------------------------------
-- Fixtures: A (fluxo permitido), B (estorno em revisão/aberto), C (outra
-- empresa com estorno em revisão -- não pode afetar A)
-- ---------------------------------------------------------------------------
insert into public.companies (id, name)
select ('97000000-0000-4000-8000-00000000000' || c)::uuid, 'pgTAP 0096 ' || c
  from unnest(array['a', 'b', 'c']) c;
insert into auth.users (id, email, aud, role) values
  ('97000000-0000-4000-8000-0000000000aa', 'wd-admin-a@local.test', 'authenticated', 'authenticated'),
  ('97000000-0000-4000-8000-0000000000ab', 'wd-admin-b@local.test', 'authenticated', 'authenticated');
insert into public.profiles (id, company_id, role) values
  ('97000000-0000-4000-8000-0000000000aa', '97000000-0000-4000-8000-00000000000a', 'company_admin'),
  ('97000000-0000-4000-8000-0000000000ab', '97000000-0000-4000-8000-00000000000b', 'company_admin')
  on conflict (id) do update set company_id = excluded.company_id, role = excluded.role;
insert into public.marketplace_payout_accounts (company_id, pix_key_type, pix_key_normalized, verification_status) values
  ('97000000-0000-4000-8000-00000000000a', 'evp', 'pgtap-0096-evp-a', 'verified'),
  ('97000000-0000-4000-8000-00000000000b', 'evp', 'pgtap-0096-evp-b', 'verified');

insert into public.vessels (id, company_id, name, type, official_capacity)
select ('97000000-0000-4000-8000-0000000000f' || c)::uuid, ('97000000-0000-4000-8000-00000000000' || c)::uuid, 'Escuna ' || c, 'escuna', 50
  from unnest(array['a', 'b', 'c']) c;
insert into public.tours (id, company_id, name, slug, active)
select ('97000000-0000-4000-8000-0000000000e' || c)::uuid, ('97000000-0000-4000-8000-00000000000' || c)::uuid, 'Passeio ' || c, 'pgtap-0096-' || c, true
  from unnest(array['a', 'b', 'c']) c;
-- saída encerrada (a liberação confere o status da saída e o
-- service_at_snapshot do pagamento, 3 dias atrás; o gatilho da 0014/0073
-- proíbe criar saída no passado, então o horário fica no futuro)
insert into public.departures (id, company_id, tour_id, vessel_id, departs_at, capacity, status)
select ('97000000-0000-4000-8000-0000000000d' || c)::uuid, ('97000000-0000-4000-8000-00000000000' || c)::uuid,
       ('97000000-0000-4000-8000-0000000000e' || c)::uuid, ('97000000-0000-4000-8000-0000000000f' || c)::uuid,
       now() + interval '1 day', 40, 'encerrada'
  from unnest(array['a', 'b', 'c']) c;
insert into public.clients (id, company_id, name)
select ('97000000-0000-4000-8000-0000000000c' || c)::uuid, ('97000000-0000-4000-8000-00000000000' || c)::uuid, 'Cliente ' || c
  from unnest(array['a', 'b', 'c']) c;
insert into public.reservations (id, company_id, departure_id, client_id, people_count, total_cents, status, source)
select ('97000000-0000-4000-8000-0000000001' || c || '1')::uuid, ('97000000-0000-4000-8000-00000000000' || c)::uuid,
       ('97000000-0000-4000-8000-0000000000d' || c)::uuid, ('97000000-0000-4000-8000-0000000000c' || c)::uuid,
       1, 15000, 'confirmada', 'manual'
  from unnest(array['a', 'b', 'c']) c;
insert into public.payments (id, company_id, reservation_id, status, amount_cents, operator_amount_cents, service_at_snapshot)
select ('97000000-0000-4000-8000-0000000002' || c || '1')::uuid, r.company_id, r.id, 'paid', 15000, 13000, now() - interval '3 days'
  from unnest(array['a', 'b', 'c']) c
  join public.reservations r on r.id = ('97000000-0000-4000-8000-0000000001' || c || '1')::uuid;
-- valor do operador bloqueado no pagamento
insert into public.marketplace_ledger_entries (company_id, entry_type, bucket, amount_cents, reference_type, reference_id, reservation_id)
select p.company_id, 'operator_blocked', 'blocked', 13000, 'payment', p.id, p.reservation_id
  from public.payments p where p.id::text like '97000000-0000-4000-8000-0000000002%';
-- estornos em revisão de B e C (pedidos reais do operador)
insert into public.marketplace_refunds (id, company_id, reservation_id, payment_id, customer_refund_cents, operator_deduction_cents,
    platform_fee_adjustment_cents, deducted_from_bucket, status, reason_code, cancelled_by_type, idempotency_key)
select ('97000000-0000-4000-8000-0000000003' || c || '1')::uuid, p.company_id, p.reservation_id, p.id, 15000, 0, 0, null,
       'manual_review', 'operator_cancellation', 'operator', 'pgtap-0096-' || c
  from unnest(array['b', 'c']) c
  join public.payments p on p.id = ('97000000-0000-4000-8000-0000000002' || c || '1')::uuid;

-- captura o resultado (ou o erro) de uma chamada sob o papel corrente; a
-- falha desfaz só a própria chamada, como acontece de verdade
create temporary table res (k text primary key, rows jsonb, err text) on commit drop;
grant select, insert on res to authenticated, service_role;
create function pg_temp.cap(p_k text, p_sql text) returns void language plpgsql as $$
declare
  v jsonb;
begin
  execute format('select coalesce(jsonb_agg(to_jsonb(t)), ''[]''::jsonb) from (%s) t', p_sql) into v;
  insert into res values (p_k, v, null);
exception when others then
  insert into res values (p_k, null, sqlerrm);
end;
$$;
grant execute on function pg_temp.cap(text, text) to authenticated, service_role;
create function pg_temp.err(p_k text) returns text language sql as $$ select coalesce(err, 'OK') from res where k = p_k; $$;
create function pg_temp.row1(p_k text) returns jsonb language sql as $$ select rows -> 0 from res where k = p_k; $$;
create function pg_temp.ledger_n(p_c text) returns int language sql as $$
  select count(*)::int from public.marketplace_ledger_entries where company_id = ('97000000-0000-4000-8000-00000000000' || p_c)::uuid;
$$;
create function pg_temp.bal(p_c text) returns jsonb language sql as $$
  select to_jsonb(b) from public.get_marketplace_operator_balances(('97000000-0000-4000-8000-00000000000' || p_c)::uuid) b;
$$;

-- ---------------------------------------------------------------------------
-- Permissões e atributos preservados
-- ---------------------------------------------------------------------------
select ok(has_function_privilege('authenticated', 'public.request_marketplace_withdrawal(int,text)', 'execute'), 'saque: authenticated executa');
select ok(not has_function_privilege('anon', 'public.request_marketplace_withdrawal(int,text)', 'execute'), 'saque: anon não executa');
select ok(not has_function_privilege('service_role', 'public.request_marketplace_withdrawal(int,text)', 'execute'), 'saque: service_role não executa');
select ok(has_function_privilege('service_role', 'public.release_marketplace_reservation_balance(uuid)', 'execute'), 'liberação: service_role executa');
select ok(not has_function_privilege('authenticated', 'public.release_marketplace_reservation_balance(uuid)', 'execute'), 'liberação: authenticated não executa');
select ok(not has_function_privilege('anon', 'public.release_marketplace_reservation_balance(uuid)', 'execute'), 'liberação: anon não executa');
select is((select prosecdef and proconfig = array['search_path=public'] from pg_proc where oid = 'public.request_marketplace_withdrawal(int,text)'::regprocedure),
  true, 'saque: SECURITY DEFINER com search_path=public');
select is((select prosecdef and proconfig = array['search_path=public'] from pg_proc where oid = 'public.release_marketplace_reservation_balance(uuid)'::regprocedure),
  true, 'liberação: SECURITY DEFINER com search_path=public');

-- ---------------------------------------------------------------------------
-- B: estorno em revisão bloqueia saque e liberação (funções reais)
-- ---------------------------------------------------------------------------
set local role authenticated;
set local request.jwt.claims to '{"sub":"97000000-0000-4000-8000-0000000000ab","role":"authenticated"}';
select pg_temp.cap('b_wd_review', $$select * from public.request_marketplace_withdrawal(100, 'pgtap-0096-wd-b-1')$$);
reset role;
set local role service_role;
set local request.jwt.claims to '{"role":"service_role"}';
select pg_temp.cap('b_rel_review', $$select * from public.release_marketplace_reservation_balance('97000000-0000-4000-8000-0000000001b1')$$);
reset role;
select is(pg_temp.err('b_wd_review'), 'MANUAL_REVIEW_PENDING', 'B: estorno em revisão bloqueia o saque');
select is(pg_temp.err('b_rel_review'), 'REFUND_PENDING', 'B: estorno em revisão bloqueia a liberação da reserva');

-- estorno ainda aberto (pending/processing): bloqueia a liberação, não o saque
update public.marketplace_refunds set status = 'pending' where id = '97000000-0000-4000-8000-0000000003b1';
set local role service_role;
set local request.jwt.claims to '{"role":"service_role"}';
select pg_temp.cap('b_rel_pending', $$select * from public.release_marketplace_reservation_balance('97000000-0000-4000-8000-0000000001b1')$$);
reset role;
set local role authenticated;
set local request.jwt.claims to '{"sub":"97000000-0000-4000-8000-0000000000ab","role":"authenticated"}';
select pg_temp.cap('b_wd_pending', $$select * from public.request_marketplace_withdrawal(100, 'pgtap-0096-wd-b-2')$$);
reset role;
update public.marketplace_refunds set status = 'processing' where id = '97000000-0000-4000-8000-0000000003b1';
set local role service_role;
set local request.jwt.claims to '{"role":"service_role"}';
select pg_temp.cap('b_rel_processing', $$select * from public.release_marketplace_reservation_balance('97000000-0000-4000-8000-0000000001b1')$$);
reset role;
select is(pg_temp.err('b_rel_pending'), 'REFUND_PENDING', 'B: estorno pending bloqueia a liberação');
select is(pg_temp.err('b_rel_processing'), 'REFUND_PENDING', 'B: estorno processing bloqueia a liberação');
select is(pg_temp.err('b_wd_pending'), 'INSUFFICIENT_AVAILABLE_BALANCE',
  'B: estorno pending não bloqueia o saque (só manual_review bloqueia); para no saldo');
select is(pg_temp.ledger_n('b'), 1, 'B: nenhuma chamada bloqueada gerou lançamento');
select is((select count(*)::int from public.marketplace_withdrawals where company_id = '97000000-0000-4000-8000-00000000000b'),
  0, 'B: nenhum saque criado');

-- estorno finalizado (failed): liberação e saque passam
update public.marketplace_refunds set status = 'failed' where id = '97000000-0000-4000-8000-0000000003b1';
set local role service_role;
set local request.jwt.claims to '{"role":"service_role"}';
select pg_temp.cap('b_rel_ok', $$select * from public.release_marketplace_reservation_balance('97000000-0000-4000-8000-0000000001b1')$$);
reset role;
set local role authenticated;
set local request.jwt.claims to '{"sub":"97000000-0000-4000-8000-0000000000ab","role":"authenticated"}';
select pg_temp.cap('b_wd_ok', $$select * from public.request_marketplace_withdrawal(100, 'pgtap-0096-wd-b-3')$$);
reset role;
select is(pg_temp.err('b_rel_ok'), 'OK', 'B: com o estorno finalizado a liberação passa');
select is(pg_temp.err('b_wd_ok'), 'OK', 'B: sem estorno em revisão o saque passa');

-- ---------------------------------------------------------------------------
-- A: fluxo permitido -- liberação, saque, saldos e lançamentos; C (outra
-- empresa) tem estorno em revisão e não afeta A
-- ---------------------------------------------------------------------------
set local role service_role;
set local request.jwt.claims to '{"role":"service_role"}';
select pg_temp.cap('a_rel', $$select * from public.release_marketplace_reservation_balance('97000000-0000-4000-8000-0000000001a1')$$);
select pg_temp.cap('a_rel_replay', $$select * from public.release_marketplace_reservation_balance('97000000-0000-4000-8000-0000000001a1')$$);
reset role;
select is(pg_temp.err('a_rel'), 'OK', 'A: liberação chamada de verdade não falha');
select is(pg_temp.row1('a_rel'), '{"reservation_id":"97000000-0000-4000-8000-0000000001a1","released_cents":13000,"is_replay":false}'::jsonb,
  'A: libera todo o bloqueado da reserva');
select is(pg_temp.row1('a_rel_replay'), '{"reservation_id":"97000000-0000-4000-8000-0000000001a1","released_cents":13000,"is_replay":true}'::jsonb,
  'A: reenvio da liberação é replay');
select is((select count(*)::int from public.marketplace_ledger_entries
            where reference_type = 'release' and reference_id = '97000000-0000-4000-8000-0000000001a1' and entry_type = 'operator_released'),
  2, 'A: liberação gera exatamente o par operator_released');
select is((select sum(amount_cents)::int from public.marketplace_ledger_entries
            where reference_type = 'release' and reference_id = '97000000-0000-4000-8000-0000000001a1' and bucket = 'blocked'),
  -13000, 'A: debita 13000 do bloqueado');
select is((select sum(amount_cents)::int from public.marketplace_ledger_entries
            where reference_type = 'release' and reference_id = '97000000-0000-4000-8000-0000000001a1' and bucket = 'available'),
  13000, 'A: credita 13000 no disponível');
select is(pg_temp.ledger_n('a'), 3, 'A: replay da liberação não gera lançamento');
select is((pg_temp.bal('a') ->> 'blocked_balance_cents')::int, 0, 'A: bloqueado zerado');
select is((pg_temp.bal('a') ->> 'available_balance_cents')::int, 13000, 'A: disponível 13000');

set local role authenticated;
set local request.jwt.claims to '{"sub":"97000000-0000-4000-8000-0000000000aa","role":"authenticated"}';
select pg_temp.cap('a_wd', $$select * from public.request_marketplace_withdrawal(5000, 'pgtap-0096-wd-a-1')$$);
select pg_temp.cap('a_wd_replay', $$select * from public.request_marketplace_withdrawal(5000, 'pgtap-0096-wd-a-1')$$);
select pg_temp.cap('a_wd_conflict', $$select * from public.request_marketplace_withdrawal(6000, 'pgtap-0096-wd-a-1')$$);
select pg_temp.cap('a_wd_over', $$select * from public.request_marketplace_withdrawal(8001, 'pgtap-0096-wd-a-2')$$);
reset role;
select is(pg_temp.err('a_wd'), 'OK', 'A: saque chamado de verdade não falha (estorno em revisão de C não bloqueia A)');
select is((pg_temp.row1('a_wd') - 'id'), '{"status":"pending","amount_cents":5000,"is_replay":false}'::jsonb, 'A: saque pendente de 5000');
select is((select w.company_id from public.marketplace_withdrawals w where w.id = (pg_temp.row1('a_wd') ->> 'id')::uuid),
  '97000000-0000-4000-8000-00000000000a'::uuid, 'A: saque gravado para a empresa da sessão');
select is(pg_temp.row1('a_wd_replay'), pg_temp.row1('a_wd') || '{"is_replay":true}'::jsonb, 'A: mesma chave é replay do mesmo saque');
select is(pg_temp.err('a_wd_conflict'), 'WITHDRAWAL_IDEMPOTENCY_CONFLICT', 'A: mesma chave com outro valor é conflito');
select is(pg_temp.err('a_wd_over'), 'INSUFFICIENT_AVAILABLE_BALANCE', 'A: acima do disponível é recusado');
select is((select count(*)::int from public.marketplace_ledger_entries
            where reference_type = 'withdrawal' and reference_id = (pg_temp.row1('a_wd') ->> 'id')::uuid and entry_type = 'withdrawal_reserved'),
  2, 'A: saque gera exatamente o par withdrawal_reserved');
select is(pg_temp.ledger_n('a'), 5, 'A: replay, conflito e recusa não geram lançamento');
select is((pg_temp.bal('a') ->> 'available_balance_cents')::int, 8000, 'A: disponível 8000 depois do saque');
select is((pg_temp.bal('a') ->> 'pending_withdrawal_cents')::int, 5000, 'A: 5000 em saque pendente');
select is((select count(*)::int from public.marketplace_withdrawals where company_id = '97000000-0000-4000-8000-00000000000a'),
  1, 'A: um único saque criado');

-- ---------------------------------------------------------------------------
-- C: o estorno em revisão segue bloqueando a própria reserva
-- ---------------------------------------------------------------------------
set local role service_role;
set local request.jwt.claims to '{"role":"service_role"}';
select pg_temp.cap('c_rel', $$select * from public.release_marketplace_reservation_balance('97000000-0000-4000-8000-0000000001c1')$$);
reset role;
select is(pg_temp.err('c_rel'), 'REFUND_PENDING', 'C: estorno em revisão bloqueia a liberação da própria reserva');
select is(pg_temp.ledger_n('c'), 1, 'C: sem lançamento');

-- ---------------------------------------------------------------------------
-- sem sessão de admin: recusas preservadas
-- ---------------------------------------------------------------------------
set local role authenticated;
set local request.jwt.claims to '{"sub":"97000000-0000-4000-8000-0000000000ff","role":"authenticated"}';
select pg_temp.cap('x_wd', $$select * from public.request_marketplace_withdrawal(100, 'pgtap-0096-wd-x-1')$$);
reset role;
select is(pg_temp.err('x_wd'), 'SESSION_INVALID', 'saque sem perfil continua SESSION_INVALID');
set local role service_role;
set local request.jwt.claims to '{"role":"service_role"}';
select pg_temp.cap('x_rel', $$select * from public.release_marketplace_reservation_balance('97000000-0000-4000-8000-0000000001ff')$$);
reset role;
select is(pg_temp.err('x_rel'), 'BOOKING_NOT_FOUND', 'liberação de reserva inexistente continua BOOKING_NOT_FOUND');

select * from finish();
rollback;
