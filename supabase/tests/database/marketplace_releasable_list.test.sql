-- 0098: list_marketplace_releasable_reservations -- lista, SOMENTE LEITURA,
-- das reservas cujo saldo bloqueado pode ser liberado, com os mesmos
-- critérios de release_marketplace_reservation_balance (0097), e o desempate
-- do pagamento (created_at desc, id desc) nas duas funções. A lista só indica
-- candidatos: a liberação continua revalidando tudo antes de mexer em saldo.
-- Confere: permissões efetivas (só service_role), atributos (SECURITY
-- DEFINER, search_path fixo, STABLE), saída sem dados pessoais, limite e
-- cursor inválidos, janela de 24 h (inclusive a fronteira), estorno parcial,
-- reservas bloqueadas fora do lote, empate de pagamentos, paginação por
-- cursor (inclusive empate de service_at_snapshot), que listar não altera
-- saldo e que a liberação real libera o valor anunciado sem duplicar.
-- Dados fictícios; tudo numa transação revertida no fim. Só em Supabase
-- local descartável.
begin;
create extension if not exists pgtap with schema extensions;
grant usage on schema extensions to authenticated, service_role;
set local search_path = public, extensions;

select plan(54);

-- ---------------------------------------------------------------------------
-- Fixtures. Reserva n (01..17) tem saída própria em dia diferente (overlap da
-- 0074; futuro por causa da 0014/0073) e pagamento 'p' || n.
--   01 elegível, serviço há 30 h                      -> lista 13000
--   02 serviço há 23 h (fora da janela)                -> RELEASE_NOT_YET_DUE
--   03 serviço há exatamente 24 h (fronteira)          -> lista 13000
--   04 saída agendada                                  -> DEPARTURE_NOT_CONCLUDED
--   05 reserva cancelada                               -> BOOKING_NOT_CONFIRMED
--   06 estorno pending (serviço há 100 h: o mais antigo) -> REFUND_PENDING
--   07 estorno manual_review (100 h)                   -> REFUND_PENDING
--   08 estorno parcial concluído (4000), pagamento paid -> lista 9000
--   09 empate de created_at: paid tem o maior id       -> lista 13000
--   10 empate de created_at: failed tem o maior id     -> PAYMENT_NOT_PAID
--   11 paid antigo + failed mais novo                  -> PAYMENT_NOT_PAID
--   12 já liberada                                     -> replay
--   13 já liberada e saldo bloqueado positivo depois   -> replay
--   14 nada bloqueado                                  -> NOTHING_TO_RELEASE
--   15 service_at_snapshot nulo                        -> SERVICE_SNAPSHOT_MISSING
--   16 elegível, empresa B, serviço há 35 h            -> lista 13000
--   17 elegível, serviço há 30 h (empata com 01)       -> lista 13000
--   18 estorno processing (100 h)                      -> REFUND_PENDING
--   19 estorno pending ligado a um pagamento ANTIGO (failed) da mesma
--      reserva; o pagamento escolhido é outro, paid (100 h) -> REFUND_PENDING
-- 06/07/18/19 são as mais antigas (100 h): se vazassem, ocupariam o lote.
-- Ordem esperada (service_at asc, reservation_id asc): 09 (50 h), 08 (40 h),
-- 16 (35 h), 01 (30 h), 17 (30 h), 03 (24 h).
-- ---------------------------------------------------------------------------
insert into public.companies (id, name)
select ('98000000-0000-4000-8000-00000000000' || c)::uuid, 'pgTAP 0098 ' || c
  from unnest(array['a', 'b']) c;
insert into public.vessels (id, company_id, name, type, official_capacity)
select ('98000000-0000-4000-8000-0000000000f' || c)::uuid, ('98000000-0000-4000-8000-00000000000' || c)::uuid, 'Escuna ' || c, 'escuna', 50
  from unnest(array['a', 'b']) c;
insert into public.tours (id, company_id, name, slug, active)
select ('98000000-0000-4000-8000-0000000000e' || c)::uuid, ('98000000-0000-4000-8000-00000000000' || c)::uuid, 'Passeio ' || c, 'pgtap-0098-' || c, true
  from unnest(array['a', 'b']) c;
insert into public.clients (id, company_id, name)
select ('98000000-0000-4000-8000-0000000000c' || c)::uuid, ('98000000-0000-4000-8000-00000000000' || c)::uuid, 'Cliente ' || c
  from unnest(array['a', 'b']) c;

create temporary table fx (n int primary key, c text, dep_status text, res_status text, hours int) on commit drop;
insert into fx values
  (1, 'a', 'encerrada', 'confirmada', 30), (2, 'a', 'encerrada', 'confirmada', 23),
  (3, 'a', 'encerrada', 'confirmada', 24), (4, 'a', 'agendada', 'confirmada', 30),
  (5, 'a', 'encerrada', 'cancelada', 30), (6, 'a', 'encerrada', 'confirmada', 100),
  (7, 'a', 'encerrada', 'confirmada', 100), (8, 'a', 'encerrada', 'confirmada', 40),
  (9, 'a', 'encerrada', 'confirmada', 50), (10, 'a', 'encerrada', 'confirmada', 60),
  (11, 'a', 'encerrada', 'confirmada', 70), (12, 'a', 'encerrada', 'confirmada', 80),
  (13, 'a', 'encerrada', 'confirmada', 90), (14, 'a', 'encerrada', 'confirmada', 95),
  (15, 'a', 'encerrada', 'confirmada', null), (16, 'b', 'encerrada', 'confirmada', 35),
  (17, 'a', 'encerrada', 'confirmada', 30), (18, 'a', 'encerrada', 'confirmada', 100),
  (19, 'a', 'encerrada', 'confirmada', 100);

create function pg_temp.rid(n int) returns uuid language sql immutable as $$
  select ('98000000-0000-4000-8000-0000000002' || lpad(n::text, 2, '0'))::uuid $$;

insert into public.departures (id, company_id, tour_id, vessel_id, departs_at, capacity, status)
select ('98000000-0000-4000-8000-0000000001' || lpad(n::text, 2, '0'))::uuid,
       ('98000000-0000-4000-8000-00000000000' || c)::uuid, ('98000000-0000-4000-8000-0000000000e' || c)::uuid,
       ('98000000-0000-4000-8000-0000000000f' || c)::uuid, now() + make_interval(days => n), 40, dep_status
  from fx;
insert into public.reservations (id, company_id, departure_id, client_id, people_count, total_cents, status, source)
select pg_temp.rid(n), ('98000000-0000-4000-8000-00000000000' || c)::uuid,
       ('98000000-0000-4000-8000-0000000001' || lpad(n::text, 2, '0'))::uuid,
       ('98000000-0000-4000-8000-0000000000c' || c)::uuid, 1, 15000, res_status, 'manual'
  from fx;

-- pagamento principal: id ...03nn; serviço há fx.hours (nulo na 15)
insert into public.payments (id, company_id, reservation_id, status, amount_cents, operator_amount_cents, service_at_snapshot, created_at)
select ('98000000-0000-4000-8000-0000000003' || lpad(n::text, 2, '0'))::uuid, ('98000000-0000-4000-8000-00000000000' || c)::uuid,
       pg_temp.rid(n), 'paid', 15000, 13000,
       case when hours is null then null else now() - make_interval(hours => hours) end,
       timestamptz '2026-01-01 12:00:00+00'
  from fx;
-- 09: failed com o MESMO created_at e id MENOR que o paid (...0309) -> escolhe o paid
-- 10: failed com o MESMO created_at e id MAIOR que o paid (...0310) -> escolhe o failed
-- 11: failed com created_at mais novo -> escolhe o failed
insert into public.payments (id, company_id, reservation_id, status, amount_cents, created_at) values
  ('98000000-0000-4000-8000-000000000009', '98000000-0000-4000-8000-00000000000a', pg_temp.rid(9), 'failed', 15000, timestamptz '2026-01-01 12:00:00+00'),
  ('98000000-0000-4000-8000-000000000410', '98000000-0000-4000-8000-00000000000a', pg_temp.rid(10), 'failed', 15000, timestamptz '2026-01-01 12:00:00+00'),
  ('98000000-0000-4000-8000-000000000411', '98000000-0000-4000-8000-00000000000a', pg_temp.rid(11), 'failed', 15000, timestamptz '2026-01-02 12:00:00+00'),
  ('98000000-0000-4000-8000-000000000419', '98000000-0000-4000-8000-00000000000a', pg_temp.rid(19), 'failed', 15000, timestamptz '2025-12-31 12:00:00+00');

-- valor do operador bloqueado (todas, menos a 14)
insert into public.marketplace_ledger_entries (company_id, entry_type, bucket, amount_cents, reference_type, reference_id, reservation_id)
select p.company_id, 'operator_blocked', 'blocked', 13000, 'payment', p.id, p.reservation_id
  from public.payments p
  where p.id::text like '98000000-0000-4000-8000-0000000003%' and p.reservation_id <> pg_temp.rid(14);

-- 06/07/18: estorno aberto / em revisão / processing; 08: estorno parcial
-- concluído; 19: estorno aberto no pagamento antigo (failed) da reserva
insert into public.marketplace_refunds (id, company_id, reservation_id, payment_id, customer_refund_cents, operator_deduction_cents,
    platform_fee_adjustment_cents, deducted_from_bucket, status, reason_code, cancelled_by_type, idempotency_key)
select ('98000000-0000-4000-8000-0000000005' || lpad(n::text, 2, '0'))::uuid, '98000000-0000-4000-8000-00000000000a', pg_temp.rid(n),
       ('98000000-0000-4000-8000-000000000' || v.pay)::uuid, v.cust, v.ded, 0, v.bucket, v.st,
       'operator_cancellation', 'operator', 'pgtap-0098-' || n
  from (values (6, 'pending', 15000, 0, null, '306'), (7, 'manual_review', 15000, 0, null, '307'),
               (8, 'completed', 5000, 4000, 'blocked', '308'), (18, 'processing', 15000, 0, null, '318'),
               (19, 'pending', 15000, 0, null, '419'))
       v(n, st, cust, ded, bucket, pay);
insert into public.marketplace_ledger_entries (company_id, entry_type, bucket, amount_cents, reference_type, reference_id, reservation_id) values
  ('98000000-0000-4000-8000-00000000000a', 'customer_refund_reserved', 'blocked', -4000, 'refund', '98000000-0000-4000-8000-000000000508', pg_temp.rid(8)),
  ('98000000-0000-4000-8000-00000000000a', 'customer_refund_reserved', 'refund_pending', 4000, 'refund', '98000000-0000-4000-8000-000000000508', pg_temp.rid(8)),
  ('98000000-0000-4000-8000-00000000000a', 'customer_refund_completed', 'refund_pending', -4000, 'refund', '98000000-0000-4000-8000-000000000508', pg_temp.rid(8));

-- 12/13: já liberadas (par da liberação); 13 recebe saldo bloqueado depois
insert into public.marketplace_ledger_entries (company_id, entry_type, bucket, amount_cents, reference_type, reference_id, reservation_id)
select '98000000-0000-4000-8000-00000000000a', 'operator_released', b.bucket, b.amt, 'release', pg_temp.rid(n), pg_temp.rid(n)
  from unnest(array[12, 13]) n
  cross join (values ('blocked', -13000), ('available', 13000)) b(bucket, amt);
insert into public.marketplace_ledger_entries (company_id, entry_type, bucket, amount_cents, reference_type, reference_id, reservation_id) values
  ('98000000-0000-4000-8000-00000000000a', 'customer_refund_failed', 'blocked', 500, 'refund', '98000000-0000-4000-8000-000000000513', pg_temp.rid(13));

-- ---------------------------------------------------------------------------
-- Utilitários: captura resultado ou erro sob o papel corrente
-- ---------------------------------------------------------------------------
create temporary table res (k text primary key, rows jsonb, err text, state text) on commit drop;
grant select, insert on res to authenticated, service_role, anon;
create function pg_temp.cap(p_k text, p_sql text) returns void language plpgsql as $$
declare
  v jsonb;
begin
  execute format('select coalesce(jsonb_agg(to_jsonb(t)), ''[]''::jsonb) from (%s) t', p_sql) into v;
  insert into res values (p_k, v, null, null);
exception when others then
  insert into res values (p_k, null, sqlerrm, sqlstate);
end;
$$;
grant execute on function pg_temp.cap(text, text) to authenticated, service_role, anon;
create function pg_temp.err(p_k text) returns text language sql as $$ select coalesce(state || ' ' || err, 'OK') from res where k = p_k; $$;
-- reservas da página como lista de números (n), na ordem devolvida
create function pg_temp.page(p_k text) returns int[] language sql as $$
  select coalesce(array_agg(right(e ->> 'reservation_id', 2)::int order by o), '{}')
    from res, jsonb_array_elements(rows) with ordinality j(e, o) where k = p_k $$;
create function pg_temp.ledger_sig() returns text language sql as $$
  select count(*)::text || '/' || coalesce(sum(amount_cents), 0)::text || '/' || coalesce(sum(abs(amount_cents)), 0)::text
    from public.marketplace_ledger_entries where company_id::text like '98000000-0000-4000-8000-00000000000%' $$;
create function pg_temp.pairs(n int) returns int language sql as $$
  select count(*)::int from public.marketplace_ledger_entries
    where reference_type = 'release' and reference_id = pg_temp.rid(n) $$;

create temporary table before_sig on commit drop as select pg_temp.ledger_sig() as sig;
-- assinatura das linhas (não só agregado) para conferir que listar não grava
create temporary table before_rows on commit drop as
  select id from public.marketplace_ledger_entries where company_id::text like '98000000-0000-4000-8000-00000000000%';

-- ---------------------------------------------------------------------------
-- 1) Permissões efetivas e atributos
-- ---------------------------------------------------------------------------
select has_function('public', 'list_marketplace_releasable_reservations', array['integer', 'timestamp with time zone', 'uuid'],
  'função de lista existe com (int, timestamptz, uuid)');
select ok(has_function_privilege('service_role', 'public.list_marketplace_releasable_reservations(int,timestamptz,uuid)', 'execute'),
  'service_role executa a lista');
select ok(not has_function_privilege('authenticated', 'public.list_marketplace_releasable_reservations(int,timestamptz,uuid)', 'execute'),
  'authenticated não executa a lista');
select ok(not has_function_privilege('anon', 'public.list_marketplace_releasable_reservations(int,timestamptz,uuid)', 'execute'),
  'anon não executa a lista');
select ok(not exists (
    select 1 from pg_proc p, aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
    where p.oid = 'public.list_marketplace_releasable_reservations(int,timestamptz,uuid)'::regprocedure
      and a.grantee = 0 and a.privilege_type = 'EXECUTE'),
  'PUBLIC não tem EXECUTE na lista');
select is(
  (select prosecdef::text || '|' || array_to_string(proconfig, ',') || '|' || provolatile::text
     from pg_proc where oid = 'public.list_marketplace_releasable_reservations(int,timestamptz,uuid)'::regprocedure),
  'true|search_path=public|s',
  'lista é SECURITY DEFINER, search_path fixo, STABLE');
select is(
  pg_get_function_result('public.list_marketplace_releasable_reservations(int,timestamptz,uuid)'::regprocedure),
  'TABLE(reservation_id uuid, company_id uuid, payment_id uuid, service_at_snapshot timestamp with time zone, releasable_cents bigint)',
  'saída só com ids, horário do serviço e valor (sem dados pessoais)');
-- a liberação continua só do service_role e com os mesmos atributos
select is(
  (select prosecdef::text || '|' || array_to_string(proconfig, ',')
     from pg_proc where oid = 'public.release_marketplace_reservation_balance(uuid)'::regprocedure),
  'true|search_path=public', 'liberação continua SECURITY DEFINER com search_path fixo');
select ok(has_function_privilege('service_role', 'public.release_marketplace_reservation_balance(uuid)', 'execute')
      and not has_function_privilege('authenticated', 'public.release_marketplace_reservation_balance(uuid)', 'execute')
      and not has_function_privilege('anon', 'public.release_marketplace_reservation_balance(uuid)', 'execute'),
  'liberação continua executável só pelo service_role');
-- a tabela de estornos continua sem acesso direto do service_role (0055)
select ok(not has_table_privilege('service_role', 'public.marketplace_refunds', 'select')
      and not has_any_column_privilege('service_role', 'public.marketplace_refunds', 'select'),
  'service_role continua sem SELECT na tabela de estornos');

-- chamadas reais sob cada papel
set local role anon;
select pg_temp.cap('anon', $$select * from public.list_marketplace_releasable_reservations(10)$$);
reset role;
set local role authenticated;
select pg_temp.cap('auth', $$select * from public.list_marketplace_releasable_reservations(10)$$);
reset role;
select is(pg_temp.err('anon') like '42501 %', true, 'anon chamando a lista: permissão negada');
select is(pg_temp.err('auth') like '42501 %', true, 'authenticated chamando a lista: permissão negada');

-- ---------------------------------------------------------------------------
-- 2) Limite e cursor inválidos (como service_role)
-- ---------------------------------------------------------------------------
set local role service_role;
select pg_temp.cap('lim_null', $$select * from public.list_marketplace_releasable_reservations(null)$$);
select pg_temp.cap('lim_0', $$select * from public.list_marketplace_releasable_reservations(0)$$);
select pg_temp.cap('lim_neg', $$select * from public.list_marketplace_releasable_reservations(-1)$$);
select pg_temp.cap('lim_201', $$select * from public.list_marketplace_releasable_reservations(201)$$);
select pg_temp.cap('lim_1', $$select * from public.list_marketplace_releasable_reservations(1)$$);
select pg_temp.cap('lim_200', $$select * from public.list_marketplace_releasable_reservations(200)$$);
select pg_temp.cap('cur_ts', $$select * from public.list_marketplace_releasable_reservations(10, now(), null)$$);
select pg_temp.cap('cur_id', $$select * from public.list_marketplace_releasable_reservations(10, null, '98000000-0000-4000-8000-000000000201')$$);
reset role;
select is(pg_temp.err('lim_null'), '22023 INVALID_LIMIT', 'limite nulo recusado');
select is(pg_temp.err('lim_0'), '22023 INVALID_LIMIT', 'limite 0 recusado');
select is(pg_temp.err('lim_neg'), '22023 INVALID_LIMIT', 'limite negativo recusado');
select is(pg_temp.err('lim_201'), '22023 INVALID_LIMIT', 'limite 201 recusado');
select is(pg_temp.page('lim_1'), array[9], 'limite 1 aceito: só a primeira');
select is(pg_temp.page('lim_200'), array[9, 8, 16, 1, 17, 3], 'limite 200 aceito');
select is(pg_temp.err('cur_ts'), '22023 INVALID_CURSOR', 'cursor só com o horário recusado');
select is(pg_temp.err('cur_id'), '22023 INVALID_CURSOR', 'cursor só com o id recusado');

-- ---------------------------------------------------------------------------
-- 3) Conteúdo: critérios, valores, empate, bloqueadas fora do lote
-- ---------------------------------------------------------------------------
set local role service_role;
select pg_temp.cap('all', $$select * from public.list_marketplace_releasable_reservations(50)$$);
select pg_temp.cap('p1', $$select * from public.list_marketplace_releasable_reservations(2)$$);
reset role;
select is(pg_temp.page('all'), array[9, 8, 16, 1, 17, 3],
  'lista exatamente as elegíveis, por service_at asc e reservation_id asc');
select is(
  (select jsonb_object_agg(right(e ->> 'reservation_id', 2), (e ->> 'releasable_cents')::int)
     from res, jsonb_array_elements(rows) e where k = 'all'),
  '{"01": 13000, "03": 13000, "08": 9000, "09": 13000, "16": 13000, "17": 13000}'::jsonb,
  'valor anunciado = saldo bloqueado restante (08 já descontou o estorno parcial de 4000)');
select is(
  (select e ->> 'payment_id' from res, jsonb_array_elements(rows) e where k = 'all' and right(e ->> 'reservation_id', 2) = '09'),
  '98000000-0000-4000-8000-000000000309',
  'empate de created_at: escolhe o pagamento de maior id (o paid)');
select is(
  (select e ->> 'company_id' from res, jsonb_array_elements(rows) e where k = 'all' and right(e ->> 'reservation_id', 2) = '16'),
  '98000000-0000-4000-8000-00000000000b', 'company_id devolvido é o da reserva');
select is(
  (select (e ->> 'service_at_snapshot')::timestamptz from res, jsonb_array_elements(rows) e where k = 'all' and right(e ->> 'reservation_id', 2) = '03'),
  now() - interval '24 hours', 'fronteira: serviço há exatamente 24 h entra');
select is(pg_temp.page('p1'), array[9, 8],
  'bloqueadas (06/07, as mais antigas) não ocupam o lote de 2');

-- ---------------------------------------------------------------------------
-- 4) Paginação por cursor, inclusive empate de service_at (01 e 17)
-- ---------------------------------------------------------------------------
set local role service_role;
select pg_temp.cap('p2', format($$select * from public.list_marketplace_releasable_reservations(2, %L, %L)$$,
  now() - interval '40 hours', pg_temp.rid(8)));
select pg_temp.cap('p3', format($$select * from public.list_marketplace_releasable_reservations(2, %L, %L)$$,
  now() - interval '30 hours', pg_temp.rid(1)));
select pg_temp.cap('p4', format($$select * from public.list_marketplace_releasable_reservations(2, %L, %L)$$,
  now() - interval '24 hours', pg_temp.rid(3)));
-- cursor apontando para uma reserva bloqueada (06): continua a partir dela
select pg_temp.cap('p_blk', format($$select * from public.list_marketplace_releasable_reservations(2, %L, %L)$$,
  now() - interval '100 hours', pg_temp.rid(6)));
reset role;
select is(pg_temp.page('p2'), array[16, 1], 'página 2 depois do cursor (08)');
select is(pg_temp.page('p3'), array[17, 3], 'página 3: empate de horário resolvido pelo id (17 depois de 01)');
select is(pg_temp.err('p4'), 'OK', 'cursor depois da última: chamada sem erro');
select is(pg_temp.page('p4'), '{}'::int[], 'depois da última, página vazia');
select is(pg_temp.page('p_blk'), array[9, 8], 'cursor numa reserva bloqueada avança para as seguintes');

-- ---------------------------------------------------------------------------
-- 5) Listar não altera saldo
-- ---------------------------------------------------------------------------
select is(pg_temp.ledger_sig(), (select sig from before_sig), 'listar não muda contagem nem somas do ledger');
select ok(not exists (
    select id from public.marketplace_ledger_entries where company_id::text like '98000000-0000-4000-8000-00000000000%'
    except select id from before_rows),
  'listar não grava nenhum lançamento');

-- ---------------------------------------------------------------------------
-- 6) Liberação real: mesmo critério e desempate; libera o valor anunciado
-- ---------------------------------------------------------------------------
set local role service_role;
select pg_temp.cap('rel_' || n, format($$select * from public.release_marketplace_reservation_balance(%L)$$, pg_temp.rid(n)))
  from generate_series(1, 19) n;
reset role;

select is(
  (select jsonb_object_agg(right(e ->> 'reservation_id', 2), (e ->> 'releasable_cents')::int)
     from res, jsonb_array_elements(rows) e where k = 'all'),
  (select jsonb_object_agg(lpad(n::text, 2, '0'), (rows -> 0 ->> 'released_cents')::int)
     from generate_series(1, 19) n join res on res.k = 'rel_' || n
     where res.err is null and (rows -> 0 ->> 'is_replay') = 'false'),
  'liberadas de verdade = exatamente as listadas, com o valor anunciado');
select is(pg_temp.err('rel_2'), 'P0001 RELEASE_NOT_YET_DUE', '02 (23 h) recusada pela liberação');
select is(pg_temp.err('rel_4'), 'P0001 DEPARTURE_NOT_CONCLUDED', '04 (saída agendada) recusada');
select is(pg_temp.err('rel_5'), 'P0001 BOOKING_NOT_CONFIRMED', '05 (cancelada) recusada');
select is(pg_temp.err('rel_6'), 'P0001 REFUND_PENDING', '06 (estorno pending) recusada');
select is(pg_temp.err('rel_7'), 'P0001 REFUND_PENDING', '07 (estorno manual_review) recusada');
select is(pg_temp.err('rel_18'), 'P0001 REFUND_PENDING', '18 (estorno processing) recusada');
select is(pg_temp.err('rel_19'), 'P0001 REFUND_PENDING', '19 (estorno aberto em outro pagamento da reserva) recusada');
select is(pg_temp.err('rel_10'), 'P0001 PAYMENT_NOT_PAID', '10: empate de created_at escolhe o failed (maior id) e recusa');
select is(pg_temp.err('rel_11'), 'P0001 PAYMENT_NOT_PAID', '11: failed mais novo escolhido, recusa');
select is((select rows -> 0 ->> 'is_replay' from res where k = 'rel_12'), 'true', '12 já liberada: replay');
select is((select rows -> 0 ->> 'is_replay' from res where k = 'rel_13'), 'true', '13 já liberada com saldo bloqueado posterior: replay');
select is(pg_temp.err('rel_14'), 'P0001 NOTHING_TO_RELEASE', '14 (nada bloqueado) recusada');
select is(pg_temp.err('rel_15'), 'P0001 SERVICE_SNAPSHOT_MISSING', '15 (snapshot nulo) recusada');
select is(pg_temp.err('rel_9') || '|' || (select rows -> 0 ->> 'released_cents' from res where k = 'rel_9'), 'OK|13000',
  '09: empate de created_at escolhe o paid (maior id) e libera');

-- sem duplicar: um par por reserva liberada, reenvio vira replay, sumiu da lista
select is((select array_agg(pg_temp.pairs(n) order by n) from unnest(array[1, 3, 8, 9, 16, 17]) n),
  array[2, 2, 2, 2, 2, 2], 'cada reserva liberada tem exatamente um par de lançamentos');
set local role service_role;
select pg_temp.cap('again_' || n, format($$select * from public.release_marketplace_reservation_balance(%L)$$, pg_temp.rid(n)))
  from unnest(array[1, 3, 8, 9, 16, 17]) n;
select pg_temp.cap('after', $$select * from public.list_marketplace_releasable_reservations(50)$$);
reset role;
select is((select count(*)::int from res where k like 'again_%' and rows -> 0 ->> 'is_replay' = 'true'), 6,
  'liberar de novo devolve replay nas seis');
select is((select array_agg(pg_temp.pairs(n) order by n) from unnest(array[1, 3, 8, 9, 16, 17]) n),
  array[2, 2, 2, 2, 2, 2], 'reenvio não duplica lançamentos');
select is(pg_temp.err('after'), 'OK', 'lista depois das liberações: chamada sem erro');
select is(pg_temp.page('after'), '{}'::int[], 'depois de liberar, nenhuma aparece mais na lista');
select is(
  (select (b.blocked_balance_cents::text || '/' || b.available_balance_cents::text)
     from public.get_marketplace_operator_balances('98000000-0000-4000-8000-00000000000b') b),
  '0/13000', 'empresa B: saldo bloqueado foi para disponível uma vez só');

select * from finish();
rollback;
