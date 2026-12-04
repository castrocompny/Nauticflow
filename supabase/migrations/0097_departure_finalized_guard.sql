-- 0097: saída encerrada é estado final no fluxo normal.
--
-- Até aqui nada no banco impedia tirar uma saída de 'encerrada': o check de
-- departures.status (0000) só limita os valores, a RLS "saidas da empresa"
-- deixa qualquer membro da empresa atualizar a linha, setDepartureStatus
-- (src/app/(app)/saidas/actions.ts) não confere o status atual e o botão de
-- cancelar só some na tela. A liberação de saldo do marketplace usa
-- 'encerrada' como condição; uma saída que volta a 'cancelada' ou 'agendada'
-- depois disso deixaria a decisão financeira sem base.
--
-- Menor ajuste: gatilho BEFORE UPDATE OF status que recusa com
-- DEPARTURE_FINALIZED quando o status antigo é 'encerrada' e o novo é outro.
-- Manter 'encerrada', editar outras colunas e as transições a partir dos
-- demais estados não mudam. Correção excepcional de uma saída encerrada fica
-- para manutenção controlada (migration), nunca para o app.
--
-- 2ª parte (abaixo): saída encerrada COM reservas não pode ser excluída, e a
-- liberação de saldo trava a empresa (for key share) e depois a reserva (for
-- share), sem travar a saída.

create or replace function public.prevent_departure_unfinalize()
returns trigger
language plpgsql
set search_path = public
as $$
begin
  if old.status = 'encerrada' and new.status is distinct from 'encerrada' then
    raise exception 'DEPARTURE_FINALIZED';
  end if;
  return new;
end;
$$;

drop trigger if exists trg_departure_finalized_guard on public.departures;
create trigger trg_departure_finalized_guard
  before update of status on public.departures
  for each row execute function public.prevent_departure_unfinalize();

comment on trigger trg_departure_finalized_guard on public.departures is
  '0097: saída encerrada é final no fluxo normal -- sair de encerrada falha com DEPARTURE_FINALIZED.';

-- ============================================================================
-- 2ª parte: exclusão de saída encerrada com reservas
-- ============================================================================
-- Excluir a saída levava as reservas em cascata (reservations.departure_id
-- on delete cascade, 0000) e, com elas, a base da decisão financeira. Recusa
-- com DEPARTURE_FINALIZED quando a saída está encerrada e tem ao menos uma
-- reserva. Continua permitido: saída encerrada SEM reserva (deleteDeparture e
-- clear_company_departures, 0070, apagam histórico vazio) e a exclusão da
-- empresa inteira (exclusão de conta/admin) -- na cascata a linha de
-- companies já não é visível, mesma exceção da 0080. SECURITY DEFINER só para
-- as duas checagens não dependerem da RLS de quem executa.

create or replace function public.prevent_finalized_departure_delete()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if old.status = 'encerrada'
     and exists (select 1 from public.reservations r where r.departure_id = old.id)
     and exists (select 1 from public.companies c where c.id = old.company_id) then
    raise exception 'DEPARTURE_FINALIZED';
  end if;
  return old;
end;
$$;

revoke all on function public.prevent_finalized_departure_delete() from public, anon, authenticated, service_role;

drop trigger if exists trg_departure_finalized_delete_guard on public.departures;
create trigger trg_departure_finalized_delete_guard
  before delete on public.departures
  for each row execute function public.prevent_finalized_departure_delete();

comment on trigger trg_departure_finalized_delete_guard on public.departures is
  '0097: saída encerrada com reservas não pode ser excluída (DEPARTURE_FINALIZED); exclusão da empresa inteira continua permitida.';

-- ============================================================================
-- 2ª parte: liberação de saldo trava a linha da reserva
-- ============================================================================
-- Corpo da 0096 copiado literalmente, com uma única mudança: a leitura da
-- reserva passa a travar, nesta ordem, advisory da reserva -> linha da
-- EMPRESA (for key share) -> linha da reserva (for share, só se ainda for da
-- empresa travada).
--   * Reserva (for share): cancelar/alterar a reserva espera a liberação
--     terminar, e a liberação relê a reserva já alterada.
--   * Empresa antes da reserva: a exclusão da empresa inteira trava companies
--     e depois apaga as reservas em cascata; o insert do lançamento pede KEY
--     SHARE na empresa (FK company_id). Travar a reserva primeiro fechava o
--     ciclo reserva -> empresa x empresa -> reserva (deadlock reproduzido no
--     cenário X7c de supabase/tests/offline/race-0097-release-lock.sh).
--     KEY SHARE só conflita com exclusão/mudança de chave de companies, não
--     com updates comuns da empresa.
--   * Empresa ou reserva que não existe mais, ou reserva que mudou de empresa
--     entre a leitura sem trava e a trava: BOOKING_NOT_FOUND, sem movimentar
--     saldo (nunca busca a empresa nova segurando a reserva).
--   * A saída NÃO é travada: depois da primeira parte desta migration,
--     'encerrada' é final; travar a saída depois da reserva inverteria a ordem
--     da exclusão em cascata (saída -> reserva).
-- A janela de 24 h a partir de service_at_snapshot não muda.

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
    order by p.created_at desc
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
