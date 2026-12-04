-- 0096: corrige "column reference ... is ambiguous" em
-- request_marketplace_withdrawal (0056) e release_marketplace_reservation_balance
-- (0055).
--
-- Problema: as duas funções são `returns table (...)` em plpgsql, e as colunas
-- de saída viram variáveis dentro do corpo. Com plpgsql.variable_conflict =
-- error (padrão do Postgres), uma coluna NÃO qualificada com o mesmo nome de
-- uma coluna de saída aborta a chamada:
--   - saque: `status` no bloqueio por estorno em manual_review;
--   - liberação: `reservation_id` no bloqueio por estorno em aberto e na soma do
--     saldo bloqueado da reserva.
-- As duas falhavam SEMPRE (antes de qualquer saldo ou lançamento), inclusive
-- no caminho permitido; o bloqueio real nunca chegava a ser avaliado.
--
-- Correção mínima: os dois corpos são copiados literalmente das versões
-- vigentes (0056 e 0055) e só essas três referências ganham alias de tabela
-- (mr., le.). Mesma assinatura, retorno, SECURITY DEFINER, search_path, travas,
-- regras de bloqueio (saque: qualquer estorno manual_review da empresa;
-- liberação: estorno pending/processing/manual_review da reserva), saldos,
-- lançamentos e mensagens de erro. Permissões reafirmadas exatamente como nas
-- versões vigentes (create or replace já as preserva).

-- ============================================================================
-- SOLICITAR SAQUE (0056) -- só o bloqueio por manual_review foi qualificado
-- ============================================================================

create or replace function public.request_marketplace_withdrawal(
  p_amount_cents int,
  p_idempotency_key text
) returns table (
  id uuid,
  status text,
  amount_cents int,
  is_replay boolean
)
language plpgsql
security definer
set search_path = public
as $$
declare
  v_company_id uuid;
  v_role text;
  v_existing record;
  v_payout record;
  v_available bigint;
  v_new_id uuid;
begin
  select p.company_id, p.role into v_company_id, v_role
    from public.profiles p
    where p.id = auth.uid();

  if v_company_id is null then
    raise exception 'SESSION_INVALID';
  end if;
  -- mesmo corte de payout accounts (0054) -- staff não movimenta dinheiro.
  if v_role not in ('company_admin', 'super_admin') then
    raise exception 'FORBIDDEN';
  end if;

  if p_amount_cents is null or p_amount_cents <= 0 then
    raise exception 'INVALID_WITHDRAWAL_AMOUNT';
  end if;
  if p_idempotency_key is null or length(p_idempotency_key) < 8 then
    raise exception 'INVALID_IDEMPOTENCY_KEY';
  end if;

  -- MESMA trava de sempre (0053/0055) -- serializa toda tentativa da mesma
  -- empresa (saque, refund tocando available) contra qualquer outra.
  -- Adquirida ANTES da checagem de replay, mesma ordem de sempre.
  perform pg_advisory_xact_lock(hashtext('marketplace_withdrawal'), hashtext(v_company_id::text));

  select w.id, w.status, w.amount_cents, w.company_id
    into v_existing
    from public.marketplace_withdrawals w
    where w.idempotency_key = p_idempotency_key;

  if found then
    if v_existing.company_id <> v_company_id or v_existing.amount_cents <> p_amount_cents then
      raise exception 'WITHDRAWAL_IDEMPOTENCY_CONFLICT';
    end if;
    return query select v_existing.id, v_existing.status, v_existing.amount_cents, true;
    return;
  end if;

  -- payout account CORRENTE e VERIFICADA -- fail closed sem os dois. Nunca
  -- aceita uma chave Pix vinda do request -- resolvida inteiramente aqui.
  select a.id, a.verification_status
    into v_payout
    from public.marketplace_payout_accounts a
    where a.company_id = v_company_id and a.status <> 'superseded'
    limit 1;

  if not found then
    raise exception 'PAYOUT_ACCOUNT_NOT_FOUND';
  end if;
  if v_payout.verification_status <> 'verified' then
    raise exception 'PAYOUT_ACCOUNT_NOT_VERIFIED';
  end if;

  -- fail closed até resolução administrativa: qualquer reembolso em
  -- manual_review desta empresa bloqueia NOVOS saques (situação financeira
  -- que precisa de atenção manual antes de mais dinheiro sair).
  if exists (
    select 1 from public.marketplace_refunds mr
    where mr.company_id = v_company_id and mr.status = 'manual_review'
  ) then
    raise exception 'MANUAL_REVIEW_PENDING';
  end if;

  -- saldo SEMPRE recalculado aqui -- nunca confia no valor exibido no
  -- browser. available_balance_cents já exclui blocked/refund_pending/
  -- withdrawal_pending por construção (soma só bucket='available').
  select available_balance_cents into v_available
    from public.get_marketplace_operator_balances(v_company_id);

  if p_amount_cents > v_available then
    raise exception 'INSUFFICIENT_AVAILABLE_BALANCE';
  end if;

  insert into public.marketplace_withdrawals (company_id, amount_cents, status, idempotency_key, payout_account_id)
  values (v_company_id, p_amount_cents, 'pending', p_idempotency_key, v_payout.id)
  returning marketplace_withdrawals.id into v_new_id;

  -- reserva no ledger: available -> withdrawal_pending. Só daqui em diante o
  -- valor deixa de contar como "disponível" -- nunca de blocked diretamente
  -- (blocked só vira available via release_marketplace_reservation_balance).
  insert into public.marketplace_ledger_entries (company_id, entry_type, bucket, amount_cents, reference_type, reference_id)
  values
    (v_company_id, 'withdrawal_reserved', 'available', -p_amount_cents, 'withdrawal', v_new_id),
    (v_company_id, 'withdrawal_reserved', 'withdrawal_pending', p_amount_cents, 'withdrawal', v_new_id);

  return query select v_new_id, 'pending'::text, p_amount_cents, false;
end;
$$;

revoke all on function public.request_marketplace_withdrawal(int, text) from public, anon, authenticated, service_role;
grant execute on function public.request_marketplace_withdrawal(int, text) to authenticated;

-- ============================================================================
-- LIBERAR SALDO DA RESERVA (0055) -- só o bloqueio por estorno e a soma do
-- bloqueado foram qualificados
-- ============================================================================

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

  select r.id, r.status, r.company_id, r.departure_id
    into v_reservation
    from public.reservations r
    where r.id = p_reservation_id;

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
