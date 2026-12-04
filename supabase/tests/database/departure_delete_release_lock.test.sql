-- 0097 (2ª parte): saída encerrada COM reservas não pode ser excluída
-- (DEPARTURE_FINALIZED), e a liberação de saldo trava a linha da reserva
-- (for share) sem travar a saída. Preserva: exclusão de saída encerrada
-- vazia, limpeza em massa (0070), exclusão da empresa inteira, cascata de
-- saídas não encerradas, regra de status da 0097 e janela de 24 horas.
-- A concorrência real (duas sessões) fica em
-- supabase/tests/offline/race-0097-release-lock.sh. Dados fictícios; tudo
-- numa transação revertida no fim. Só em Supabase local descartável.
begin;
create extension if not exists pgtap with schema extensions;
grant usage on schema extensions to authenticated, service_role;
set local search_path = public, extensions;

select plan(21);

-- ---------------------------------------------------------------------------
-- Fixtures: empresas A (exclusões e liberação), B (limpeza em massa) e Z
-- (exclusão da empresa inteira). Saídas em dias diferentes (overlap da 0074)
-- e no futuro (0014/0073 proíbe criar no passado).
-- ---------------------------------------------------------------------------
insert into public.companies (id, name)
select ('99000000-0000-4000-8000-00000000000' || c)::uuid, 'pgTAP 0097b ' || c
  from unnest(array['a', 'b', 'f']) c;
insert into auth.users (id, email, aud, role) values
  ('99000000-0000-4000-8000-0000000000aa', 'del-admin-a@local.test', 'authenticated', 'authenticated'),
  ('99000000-0000-4000-8000-0000000000ab', 'del-admin-b@local.test', 'authenticated', 'authenticated');
insert into public.profiles (id, company_id, role) values
  ('99000000-0000-4000-8000-0000000000aa', '99000000-0000-4000-8000-00000000000a', 'company_admin'),
  ('99000000-0000-4000-8000-0000000000ab', '99000000-0000-4000-8000-00000000000b', 'company_admin')
  on conflict (id) do update set company_id = excluded.company_id, role = excluded.role;
insert into public.vessels (id, company_id, name, type, official_capacity)
select ('99000000-0000-4000-8000-0000000000f' || c)::uuid, ('99000000-0000-4000-8000-00000000000' || c)::uuid, 'Escuna ' || c, 'escuna', 50
  from unnest(array['a', 'b', 'f']) c;
insert into public.tours (id, company_id, name, slug, active)
select ('99000000-0000-4000-8000-0000000000e' || c)::uuid, ('99000000-0000-4000-8000-00000000000' || c)::uuid, 'Passeio ' || c, 'pgtap-0097b-' || c, true
  from unnest(array['a', 'b', 'f']) c;
insert into public.clients (id, company_id, name)
select ('99000000-0000-4000-8000-0000000000c' || c)::uuid, ('99000000-0000-4000-8000-00000000000' || c)::uuid, 'Cliente ' || c
  from unnest(array['a', 'b', 'f']) c;

-- n: saída (e reserva, quando tem); c: empresa; s: status; r: tem reserva
insert into public.departures (id, company_id, tour_id, vessel_id, departs_at, capacity, status)
select ('99000000-0000-4000-8000-0000000001' || lpad(n::text, 2, '0'))::uuid,
       ('99000000-0000-4000-8000-00000000000' || c)::uuid, ('99000000-0000-4000-8000-0000000000e' || c)::uuid,
       ('99000000-0000-4000-8000-0000000000f' || c)::uuid, now() + make_interval(days => n), 40, s
  from (values (1, 'a', 'encerrada'), (2, 'a', 'encerrada'), (3, 'a', 'encerrada'), (4, 'a', 'agendada'),
               (5, 'b', 'encerrada'), (6, 'b', 'encerrada'), (7, 'f', 'encerrada'),
               (8, 'a', 'encerrada'), (9, 'a', 'encerrada')) v(n, c, s);
insert into public.reservations (id, company_id, departure_id, client_id, people_count, total_cents, status, source)
select ('99000000-0000-4000-8000-0000000002' || lpad(n::text, 2, '0'))::uuid,
       ('99000000-0000-4000-8000-00000000000' || c)::uuid,
       ('99000000-0000-4000-8000-0000000001' || lpad(n::text, 2, '0'))::uuid,
       ('99000000-0000-4000-8000-0000000000c' || c)::uuid, 1, 15000, 'confirmada', 'manual'
  from (values (1, 'a'), (2, 'a'), (4, 'a'), (6, 'b'), (7, 'f'), (8, 'a'), (9, 'a')) v(n, c);
-- liberação: 8 com service_at_snapshot há 23 h (fora da janela), 9 há 25 h
insert into public.payments (id, company_id, reservation_id, status, amount_cents, operator_amount_cents, service_at_snapshot)
select ('99000000-0000-4000-8000-0000000003' || lpad(n::text, 2, '0'))::uuid, '99000000-0000-4000-8000-00000000000a',
       ('99000000-0000-4000-8000-0000000002' || lpad(n::text, 2, '0'))::uuid, 'paid', 15000, 13000, now() - make_interval(hours => h)
  from (values (8, 23), (9, 25)) v(n, h);
insert into public.marketplace_ledger_entries (company_id, entry_type, bucket, amount_cents, reference_type, reference_id, reservation_id)
select p.company_id, 'operator_blocked', 'blocked', 13000, 'payment', p.id, p.reservation_id
  from public.payments p where p.id::text like '99000000-0000-4000-8000-0000000003%';

create function pg_temp.dep_exists(n int) returns boolean language sql as $$
  select exists (select 1 from public.departures where id = ('99000000-0000-4000-8000-0000000001' || lpad(n::text, 2, '0'))::uuid)
$$;
create function pg_temp.res_exists(n int) returns boolean language sql as $$
  select exists (select 1 from public.reservations where id = ('99000000-0000-4000-8000-0000000002' || lpad(n::text, 2, '0'))::uuid)
$$;

-- ---------------------------------------------------------------------------
-- 1) Saída encerrada com reserva: exclusão recusada (direto e via RLS)
-- ---------------------------------------------------------------------------
select throws_ok($$delete from public.departures where id = '99000000-0000-4000-8000-000000000101'$$,
  'P0001', 'DEPARTURE_FINALIZED', 'excluir saída encerrada com reserva é recusado');
select ok(pg_temp.dep_exists(1), 'saída 1 continua existindo');
select ok(pg_temp.res_exists(1), 'reserva da saída 1 não foi apagada em cascata');

set local role authenticated;
set local request.jwt.claims to '{"sub":"99000000-0000-4000-8000-0000000000aa","role":"authenticated"}';
select throws_ok($$delete from public.departures where id = '99000000-0000-4000-8000-000000000102'$$,
  'P0001', 'DEPARTURE_FINALIZED', 'membro da empresa (RLS) também não exclui saída encerrada com reserva');
reset role;
select ok(pg_temp.dep_exists(2) and pg_temp.res_exists(2), 'saída 2 e sua reserva continuam existindo');

-- ---------------------------------------------------------------------------
-- 2) O que continua como antes
-- ---------------------------------------------------------------------------
select lives_ok($$delete from public.departures where id = '99000000-0000-4000-8000-000000000103'$$,
  'saída encerrada SEM reserva continua podendo ser excluída');
select ok(not pg_temp.dep_exists(3), 'saída 3 foi excluída');

select lives_ok($$delete from public.departures where id = '99000000-0000-4000-8000-000000000104'$$,
  'saída agendada com reserva manual continua sendo excluída em cascata');
select ok(not pg_temp.dep_exists(4) and not pg_temp.res_exists(4), 'saída 4 e sua reserva foram removidas');

-- limpeza em massa da 0070 (empresa B): apaga a encerrada vazia, protege a com reserva
set local role authenticated;
set local request.jwt.claims to '{"sub":"99000000-0000-4000-8000-0000000000ab","role":"authenticated"}';
select lives_ok($$select * from public.clear_company_departures()$$, 'clear_company_departures continua funcionando');
reset role;
select ok(not pg_temp.dep_exists(5), 'limpeza removeu a saída encerrada vazia');
select ok(pg_temp.dep_exists(6) and pg_temp.res_exists(6), 'limpeza manteve a saída encerrada com reserva');

-- exclusão da empresa inteira (exclusão de conta/admin) continua permitida
select lives_ok($$delete from public.companies where id = '99000000-0000-4000-8000-00000000000f'$$,
  'excluir a empresa inteira continua permitido');
select ok(not pg_temp.dep_exists(7) and not pg_temp.res_exists(7), 'saída encerrada e reserva da empresa excluída foram removidas');

-- regra de status da 0097 preservada
select throws_ok($$update public.departures set status = 'cancelada' where id = '99000000-0000-4000-8000-000000000101'$$,
  'P0001', 'DEPARTURE_FINALIZED', 'regra de status da 0097 continua valendo');

-- ---------------------------------------------------------------------------
-- 3) Liberação: trava a reserva, não a saída; janela de 24 h preservada
-- ---------------------------------------------------------------------------
select ok(
  pg_get_functiondef('public.release_marketplace_reservation_balance(uuid)'::regprocedure)
    ~ 'from public\.reservations r\s+where r\.id = p_reservation_id and r\.company_id = v_company_id\s+for share;',
  'liberação trava a linha da reserva (for share) só se ainda for da empresa travada');
select ok(
  strpos(pg_get_functiondef('public.release_marketplace_reservation_balance(uuid)'::regprocedure), 'for key share') between 1
    and strpos(pg_get_functiondef('public.release_marketplace_reservation_balance(uuid)'::regprocedure), 'for share;') - 1,
  'liberação trava a empresa (for key share) ANTES da reserva -- mesma ordem da exclusão da empresa');
select ok(
  pg_get_functiondef('public.release_marketplace_reservation_balance(uuid)'::regprocedure)
    !~ 'from public\.departures d\s+where d\.id = v_reservation\.departure_id\s+for',
  'liberação não trava a linha da saída');

set local role service_role;
set local request.jwt.claims to '{"role":"service_role"}';
select throws_ok($$select * from public.release_marketplace_reservation_balance('99000000-0000-4000-8000-000000000208')$$,
  'P0001', 'RELEASE_NOT_YET_DUE', 'janela de 24 h preservada (snapshot há 23 h)');
select is((select released_cents from public.release_marketplace_reservation_balance('99000000-0000-4000-8000-000000000209')),
  13000, 'snapshot há 25 h libera o bloqueado');
reset role;
select is((select count(*)::int from public.marketplace_ledger_entries
           where reservation_id = '99000000-0000-4000-8000-000000000209' and entry_type = 'operator_released'),
  2, 'um único par operator_released');

select * from finish();
rollback;
