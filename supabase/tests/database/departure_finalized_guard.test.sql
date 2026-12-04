-- 0097: saída encerrada é estado final no fluxo normal. O banco recusa
-- tirar uma saída de 'encerrada' (DEPARTURE_FINALIZED), inclusive pelo
-- caminho do app (membro autenticado da empresa, via RLS). Manter o mesmo
-- status, editar outras colunas e as transições a partir dos demais estados
-- continuam como antes. Dados fictícios; tudo numa transação revertida no
-- fim. Só em Supabase local descartável.
begin;
create extension if not exists pgtap with schema extensions;
grant usage on schema extensions to authenticated, service_role;
set local search_path = public, extensions;

select plan(26);

-- ---------------------------------------------------------------------------
-- Fixtures: uma empresa, uma embarcação, um passeio e uma saída por caso.
-- Cada saída fica num dia diferente (o gatilho de overlap da 0074 usa o fim
-- do dia como término quando a duração é desconhecida) e no futuro (o
-- gatilho da 0014/0073 proíbe criar saída no passado).
-- ---------------------------------------------------------------------------
insert into public.companies (id, name) values
  ('98000000-0000-4000-8000-00000000000a', 'pgTAP 0097 A');
insert into auth.users (id, email, aud, role) values
  ('98000000-0000-4000-8000-0000000000aa', 'dep-admin-a@local.test', 'authenticated', 'authenticated');
insert into public.profiles (id, company_id, role) values
  ('98000000-0000-4000-8000-0000000000aa', '98000000-0000-4000-8000-00000000000a', 'company_admin')
  on conflict (id) do update set company_id = excluded.company_id, role = excluded.role;
insert into public.vessels (id, company_id, name, type, official_capacity) values
  ('98000000-0000-4000-8000-0000000000fa', '98000000-0000-4000-8000-00000000000a', 'Escuna A', 'escuna', 50);
insert into public.tours (id, company_id, name, slug, active) values
  ('98000000-0000-4000-8000-0000000000ea', '98000000-0000-4000-8000-00000000000a', 'Passeio A', 'pgtap-0097-a', true);

-- n: caso; s: status inicial
insert into public.departures (id, company_id, tour_id, vessel_id, departs_at, capacity, status)
select ('98000000-0000-4000-8000-0000000001' || lpad(n::text, 2, '0'))::uuid,
       '98000000-0000-4000-8000-00000000000a', '98000000-0000-4000-8000-0000000000ea',
       '98000000-0000-4000-8000-0000000000fa', now() + make_interval(days => n), 40, s
  from (values (1, 'encerrada'), (2, 'encerrada'), (3, 'encerrada'), (4, 'encerrada'), (5, 'encerrada'),
               (6, 'agendada'), (7, 'agendada'), (8, 'agendada'),
               (9, 'em_andamento'), (10, 'em_andamento'), (11, 'em_andamento'),
               (12, 'cancelada')) v(n, s);

create function pg_temp.dep_status(n int) returns text language sql as $$
  select status from public.departures
  where id = ('98000000-0000-4000-8000-0000000001' || lpad(n::text, 2, '0'))::uuid
$$;

-- ---------------------------------------------------------------------------
-- 1) Sair de 'encerrada' é recusado
-- ---------------------------------------------------------------------------
select throws_ok(
  $$update public.departures set status = 'cancelada' where id = '98000000-0000-4000-8000-000000000101'$$,
  'P0001', 'DEPARTURE_FINALIZED', 'encerrada -> cancelada é recusada');
select is(pg_temp.dep_status(1), 'encerrada', 'saída 1 continua encerrada');

select throws_ok(
  $$update public.departures set status = 'agendada' where id = '98000000-0000-4000-8000-000000000102'$$,
  'P0001', 'DEPARTURE_FINALIZED', 'encerrada -> agendada é recusada');
select is(pg_temp.dep_status(2), 'encerrada', 'saída 2 continua encerrada');

select throws_ok(
  $$update public.departures set status = 'em_andamento' where id = '98000000-0000-4000-8000-000000000103'$$,
  'P0001', 'DEPARTURE_FINALIZED', 'encerrada -> em_andamento é recusada');
select is(pg_temp.dep_status(3), 'encerrada', 'saída 3 continua encerrada');

-- caminho do app: membro autenticado da empresa, sujeito à RLS
set local role authenticated;
set local request.jwt.claims to '{"sub":"98000000-0000-4000-8000-0000000000aa","role":"authenticated"}';
select throws_ok(
  $$update public.departures set status = 'cancelada' where id = '98000000-0000-4000-8000-000000000105'$$,
  'P0001', 'DEPARTURE_FINALIZED', 'membro da empresa (RLS) também não cancela saída encerrada');
reset role;
select is(pg_temp.dep_status(5), 'encerrada', 'saída 5 continua encerrada');

-- ---------------------------------------------------------------------------
-- 2) Manter o mesmo status e editar outras colunas continua permitido
-- ---------------------------------------------------------------------------
select lives_ok(
  $$update public.departures set status = 'encerrada' where id = '98000000-0000-4000-8000-000000000104'$$,
  'encerrada -> encerrada (mesmo status) é aceita');
select lives_ok(
  $$update public.departures set price_cents = 12345 where id = '98000000-0000-4000-8000-000000000104'$$,
  'editar outra coluna de saída encerrada continua aceito');
select is(pg_temp.dep_status(4), 'encerrada', 'saída 4 continua encerrada');
select is((select price_cents from public.departures where id = '98000000-0000-4000-8000-000000000104'), 12345,
  'a edição de outra coluna da saída 4 foi gravada');

-- ---------------------------------------------------------------------------
-- 3) Transições a partir dos outros estados continuam como antes
-- ---------------------------------------------------------------------------
select lives_ok($$update public.departures set status = 'em_andamento' where id = '98000000-0000-4000-8000-000000000106'$$,
  'agendada -> em_andamento aceita');
select is(pg_temp.dep_status(6), 'em_andamento', 'saída 6 em_andamento');
select lives_ok($$update public.departures set status = 'cancelada' where id = '98000000-0000-4000-8000-000000000107'$$,
  'agendada -> cancelada aceita');
select is(pg_temp.dep_status(7), 'cancelada', 'saída 7 cancelada');
select lives_ok($$update public.departures set status = 'encerrada' where id = '98000000-0000-4000-8000-000000000108'$$,
  'agendada -> encerrada aceita');
select is(pg_temp.dep_status(8), 'encerrada', 'saída 8 encerrada');
select lives_ok($$update public.departures set status = 'encerrada' where id = '98000000-0000-4000-8000-000000000109'$$,
  'em_andamento -> encerrada aceita');
select is(pg_temp.dep_status(9), 'encerrada', 'saída 9 encerrada');
select lives_ok($$update public.departures set status = 'cancelada' where id = '98000000-0000-4000-8000-000000000110'$$,
  'em_andamento -> cancelada aceita');
select is(pg_temp.dep_status(10), 'cancelada', 'saída 10 cancelada');
select lives_ok($$update public.departures set status = 'agendada' where id = '98000000-0000-4000-8000-000000000111'$$,
  'em_andamento -> agendada aceita');
select is(pg_temp.dep_status(11), 'agendada', 'saída 11 agendada');
select lives_ok($$update public.departures set status = 'agendada' where id = '98000000-0000-4000-8000-000000000112'$$,
  'cancelada -> agendada aceita');
select is(pg_temp.dep_status(12), 'agendada', 'saída 12 agendada');

select * from finish();
rollback;
