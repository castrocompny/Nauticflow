-- 0098: lista das reservas cujo saldo bloqueado do marketplace pode ser
-- liberado, SOMENTE LEITURA, e desempate previsível do pagamento.
--
-- 1) release_marketplace_reservation_balance (0097) é recriada mudando só a
--    escolha do pagamento: o mais recente entre TODOS os status, por
--    created_at desc, id desc (antes só created_at desc: com dois pagamentos
--    no mesmo instante -- um paid e um failed, permitido pelo índice
--    payments_one_active_per_reservation da 0052 -- a escolha dependia do
--    plano). Só depois exige 'paid'. O resto do corpo, inclusive a ordem das
--    travas (advisory da reserva -> empresa for key share -> reserva for
--    share), a janela de 24 h e as permissões, é literal à 0097.
--
-- 2) list_marketplace_releasable_reservations(p_limit, p_after_service_at,
--    p_after_reservation_id) devolve os candidatos com os mesmos critérios da
--    liberação: sem lançamento de liberação já feito (o que a liberação
--    trataria como replay); empresa e reserva existentes; reserva
--    confirmada; nenhum estorno pending/processing/manual_review da reserva;
--    pagamento escolhido como acima e 'paid'; saída encerrada;
--    service_at_snapshot preenchido e + 24 h <= now(); saldo bloqueado da
--    reserva > 0 (já líquido de estorno parcial: customer_refund_reserved
--    tira de blocked e customer_refund_failed devolve). releasable_cents é
--    esse saldo, o mesmo valor que a liberação moveria.
--    * Só lê: não grava lançamento, não trava linha e não chama a liberação.
--      A lista é uma fotografia; a liberação continua revalidando tudo, sob
--      as travas, antes de mexer em saldo.
--    * Sem dados pessoais: só ids, horário do serviço e valor.
--    * SECURITY DEFINER com search_path fixo, para ler marketplace_refunds
--      sem dar SELECT ao service_role nessa tabela (a 0055 revogou). Execução
--      só pelo service_role; vê todas as empresas, então só serviço interno.
--    * p_limit de 1 a 200; nulo ou fora disso -> INVALID_LIMIT (22023).
--      Cursor: os dois p_after_* juntos ou nenhum -> senão INVALID_CURSOR
--      (22023). Ordem: service_at_snapshot asc, reservation_id asc; página
--      seguinte = (service_at_snapshot, reservation_id) > cursor. Reservas
--      bloqueadas não aparecem, então não ocupam o lote; o chamador avança
--      pelo último item examinado mesmo quando a liberação recusar.

create or replace function public.release_marketplace_reservation_balance(
  p_reservation_id uuid
) returns table (
  reservation_id uuid,
  released_cents int,
  is_replay boolean
)
language plpgsql
security definer
set search_path = public
as $$
declare
  v_reservation record;
  v_payment record;
  v_departure_status text;
  v_remaining_blocked bigint;
  v_already_released_cents bigint;
  v_company_id uuid;
begin
  perform pg_advisory_xact_lock(hashtext('marketplace_reservation_balance'), hashtext(p_reservation_id::text));

  select amount_cents into v_already_released_cents
    from public.marketplace_ledger_entries
    where reference_type = 'release' and reference_id = p_reservation_id
      and entry_type = 'operator_released' and bucket = 'available';

  if found then
    return query select p_reservation_id, v_already_released_cents::int, true;
    return;
  end if;

  select r.company_id into v_company_id
    from public.reservations r
    where r.id = p_reservation_id;

  if not found then
    raise exception 'BOOKING_NOT_FOUND';
  end if;

  perform 1 from public.companies c
    where c.id = v_company_id
    for key share;

  if not found then
    raise exception 'BOOKING_NOT_FOUND';
  end if;

  select r.id, r.status, r.company_id, r.departure_id
    into v_reservation
    from public.reservations r
    where r.id = p_reservation_id and r.company_id = v_company_id
    for share;

  if not found then
    raise exception 'BOOKING_NOT_FOUND';
  end if;
  if v_reservation.status <> 'confirmada' then
    raise exception 'BOOKING_NOT_CONFIRMED';
  end if;

  -- REVISÃO 0055: qualquer reembolso ainda em aberto (pending/processing)
  -- pra esta reserva barra a liberação -- precisa ser resolvido (completed
  -- ou failed) primeiro. manual_review também barra (ainda não é um estado
  -- final). Only completed/failed deixam passar.
  if exists (
    select 1 from public.marketplace_refunds mr
    where mr.reservation_id = p_reservation_id and mr.status in ('pending', 'processing', 'manual_review')
  ) then
    raise exception 'REFUND_PENDING';
  end if;

  select p.id, p.status, p.operator_amount_cents, p.service_at_snapshot
    into v_payment
    from public.payments p
    where p.reservation_id = p_reservation_id
    order by p.created_at desc, p.id desc
    limit 1;

  if not found or v_payment.status <> 'paid' then
    raise exception 'PAYMENT_NOT_PAID';
  end if;

  select d.status into v_departure_status
    from public.departures d
    where d.id = v_reservation.departure_id;

  if not found or v_departure_status <> 'encerrada' then
    raise exception 'DEPARTURE_NOT_CONCLUDED';
  end if;

  if v_payment.service_at_snapshot is null then
    raise exception 'SERVICE_SNAPSHOT_MISSING';
  end if;

  if v_payment.service_at_snapshot + interval '24 hours' > now() then
    raise exception 'RELEASE_NOT_YET_DUE';
  end if;

  select coalesce(sum(le.amount_cents), 0) into v_remaining_blocked
    from public.marketplace_ledger_entries le
    where le.reservation_id = p_reservation_id and le.bucket = 'blocked';

  if v_remaining_blocked <= 0 then
    raise exception 'NOTHING_TO_RELEASE';
  end if;

  begin
    insert into public.marketplace_ledger_entries (company_id, entry_type, bucket, amount_cents, reference_type, reference_id, reservation_id)
    values
      (v_reservation.company_id, 'operator_released', 'blocked', -v_remaining_blocked, 'release', p_reservation_id, p_reservation_id),
      (v_reservation.company_id, 'operator_released', 'available', v_remaining_blocked, 'release', p_reservation_id, p_reservation_id);

    return query select p_reservation_id, v_remaining_blocked::int, false;
    return;
  exception
    when unique_violation then
      select amount_cents into v_already_released_cents
        from public.marketplace_ledger_entries
        where reference_type = 'release' and reference_id = p_reservation_id
          and entry_type = 'operator_released' and bucket = 'available';
      return query select p_reservation_id, v_already_released_cents::int, true;
      return;
  end;
end;
$$;

revoke all on function public.release_marketplace_reservation_balance(uuid) from public, anon, authenticated;
grant execute on function public.release_marketplace_reservation_balance(uuid) to service_role;

create or replace function public.list_marketplace_releasable_reservations(
  p_limit int,
  p_after_service_at timestamptz default null,
  p_after_reservation_id uuid default null
) returns table (
  reservation_id uuid,
  company_id uuid,
  payment_id uuid,
  service_at_snapshot timestamptz,
  releasable_cents bigint
)
language plpgsql
stable
security definer
set search_path = public
as $$
begin
  if p_limit is null or p_limit < 1 or p_limit > 200 then
    raise exception 'INVALID_LIMIT' using errcode = '22023';
  end if;
  if (p_after_service_at is null) <> (p_after_reservation_id is null) then
    raise exception 'INVALID_CURSOR' using errcode = '22023';
  end if;

  return query
  select r.id, r.company_id, lp.id, lp.service_at_snapshot, bl.blocked_cents
    from public.reservations r
    join public.companies c on c.id = r.company_id
    join public.departures d on d.id = r.departure_id
    cross join lateral (
      select p.id, p.status, p.service_at_snapshot
        from public.payments p
        where p.reservation_id = r.id
        order by p.created_at desc, p.id desc
        limit 1
    ) lp
    cross join lateral (
      select coalesce(sum(le.amount_cents), 0)::bigint as blocked_cents
        from public.marketplace_ledger_entries le
        where le.reservation_id = r.id and le.bucket = 'blocked'
    ) bl
    where r.status = 'confirmada'
      and lp.status = 'paid'
      and d.status = 'encerrada'
      and lp.service_at_snapshot is not null
      and lp.service_at_snapshot + interval '24 hours' <= now()
      and bl.blocked_cents > 0
      and not exists (
        select 1 from public.marketplace_ledger_entries rl
        where rl.reference_type = 'release' and rl.reference_id = r.id
          and rl.entry_type = 'operator_released' and rl.bucket = 'available'
      )
      and not exists (
        select 1 from public.marketplace_refunds mr
        where mr.reservation_id = r.id and mr.status in ('pending', 'processing', 'manual_review')
      )
      and (p_after_service_at is null
           or (lp.service_at_snapshot, r.id) > (p_after_service_at, p_after_reservation_id))
    order by lp.service_at_snapshot, r.id
    limit p_limit;
end;
$$;

revoke all on function public.list_marketplace_releasable_reservations(int, timestamptz, uuid) from public, anon, authenticated;
grant execute on function public.list_marketplace_releasable_reservations(int, timestamptz, uuid) to service_role;

comment on function public.list_marketplace_releasable_reservations(int, timestamptz, uuid) is
  'Somente leitura: candidatos a release_marketplace_reservation_balance, com os mesmos critérios e o mesmo pagamento escolhido (created_at desc, id desc). Não libera nada; a liberação revalida tudo. Só service_role. Ver 0098.';
