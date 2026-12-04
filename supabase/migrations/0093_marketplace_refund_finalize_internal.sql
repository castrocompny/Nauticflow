-- ============================================================================
-- 0093 -- Finalização de estorno do marketplace pelo webhook, sem sessão de
-- operador, com trava de linha; fim da finalização manual por company_admin.
--
-- Aplicada SÓ em Supabase local descartável (Docker), com dados fictícios.
-- Nunca aplicada em ambiente remoto. pgTAP correspondente:
-- supabase/tests/database/marketplace_refund_finalize.test.sql.
--
-- Problemas (confirmados por leitura):
--  1. reconcile_marketplace_refund_webhook_event (0060), granted só a
--     service_role, chama complete_marketplace_refund_request (0055), que exige
--     auth.uid() de um company_admin/super_admin. Pelo webhook auth.uid() é
--     nulo -> SESSION_INVALID -> PAYMENT_REFUNDED/DENIED nunca finalizam e o
--     valor fica preso em refund_pending.
--  2. As duas funções usam colunas sem qualificar (`id`, `status`) com os
--     mesmos nomes de parâmetros OUT de `returns table (...)`. Com
--     plpgsql.variable_conflict=error (padrão) a chamada falha com "column
--     reference is ambiguous" -- mesma classe de defeito corrigida na 0089.
--  3. complete_marketplace_refund_request está granted a authenticated: um
--     company_admin pode marcar estorno como concluído (p_succeeded=true) sem
--     confirmação do provider. Nenhum código em src/ chama essa função.
--  4. Leitura do status seguida de update sem `for update`: dois eventos
--     concorrentes passavam os dois pela checagem.
--  5. Correlação 2 (único pedido em aberto do pagamento) aceitava um pedido que
--     já tinha OUTRO provider_refund_id gravado -- finalizaria o pedido errado.
--  6. Evento SEM provider_refund_id também passava pela correlação 2 e
--     finalizava o único pedido em aberto da cobrança, que pode ser outro
--     estorno (achado de prioridade alta da revisão Codex).
--  7. Com ID presente e sem vínculo exato, a correlação 2 contava só os
--     pedidos abertos compatíveis: com um aberto vinculado a ref_A e outro sem
--     ID, um evento ref_B pegava o segundo como "único" e o finalizava (achado
--     1 da revisão Codex seguinte). Volta a regra da 0060: único aberto na
--     cobrança inteira, sem outro ID vinculado.
--  8. Contagem e escolha do pedido em instruções separadas, sem a trava que
--     create_marketplace_refund_request (0091) usa: um pedido criado em
--     paralelo podia ficar fora da contagem e entrar na escolha (revisão Codex
--     seguinte; reproduzido com duas sessões no laboratório local).
--  9. Correlação exata feita uma vez só, antes de esperar as travas de linha:
--     se mark_marketplace_refund_processing (0094) gravava o mesmo id nesse
--     intervalo, o pedido saía da regra do único aberto por já ter id e o
--     webhook criava manual_review em vez de finalizar (revisão Codex da 0094;
--     reproduzido em supabase/tests/offline/race-0094-0093-refund-id.sh).
--     Agora a correlação exata é refeita depois do `for update`.
--
-- Decisões:
--  - Nova finalize_marketplace_refund_internal: sem auth.uid(), trava a linha,
--    colunas qualificadas, só age em pending/processing, mesmos lançamentos de
--    ledger da 0055 (idempotentes pelo índice único do ledger). Nenhum papel
--    tem EXECUTE; só é chamada por funções SECURITY DEFINER do mesmo owner.
--  - reconcile_marketplace_refund_webhook_event: mesma assinatura, retorno e
--    grants da 0060; trava os pedidos candidatos; replay de pedido já
--    finalizado é no_op antes da checagem de valor; provider_refund_id
--    divergente nunca correlaciona (cai em manual_review). Sem vínculo exato,
--    só associa o pedido que for o único aberto da cobrança inteira e não
--    tiver ID; senão manual_review sem tocar em pedidos, saldo ou ledger.
--    Pega a trava consultiva de reserva da 0091 antes de qualquer trava de
--    linha (serializa com a criação de pedidos) e conta/escolhe o candidato
--    numa única instrução. Sem
--    provider_refund_id não há correlação (o valor não substitui o ID):
--    manual_review idempotente pela chave da 0060, sem tocar em pedidos,
--    saldo ou ledger; reenvio devolve no_op.
--  - complete_marketplace_refund_request: mantida a assinatura, sem EXECUTE
--    para nenhum papel e corpo que só lança FORBIDDEN. Estorno só é concluído
--    pelo webhook do provider.
--  - 0055 e 0060 não são editadas.
-- ============================================================================

create or replace function public.finalize_marketplace_refund_internal(
  p_refund_id uuid,
  p_succeeded boolean,
  p_provider_refund_id text
) returns table (refund_id uuid, refund_status text)
language plpgsql
security definer
set search_path = public
as $$
declare
  v_r record;
begin
  if p_refund_id is null or p_succeeded is null then
    raise exception 'INVALID_ARGUMENT';
  end if;

  select r.id, r.company_id, r.reservation_id, r.status, r.operator_deduction_cents,
         r.deducted_from_bucket, r.provider_refund_id
    into v_r
    from public.marketplace_refunds r
    where r.id = p_refund_id
    for update;

  if not found then
    raise exception 'REFUND_NOT_FOUND';
  end if;

  if v_r.status not in ('pending', 'processing') then
    -- já finalizado ou em manual_review: replay idempotente, sem efeito.
    return query select v_r.id, v_r.status;
    return;
  end if;

  if p_succeeded then
    if p_provider_refund_id is not null and v_r.provider_refund_id is not null
       and v_r.provider_refund_id <> p_provider_refund_id then
      raise exception 'PROVIDER_REFUND_ID_MISMATCH';
    end if;

    update public.marketplace_refunds r
      set status = 'completed',
          provider_refund_id = coalesce(r.provider_refund_id, p_provider_refund_id),
          updated_at = now()
      where r.id = v_r.id;

    if v_r.deducted_from_bucket is not null then
      insert into public.marketplace_ledger_entries (company_id, entry_type, bucket, amount_cents, reference_type, reference_id, reservation_id)
      values (v_r.company_id, 'customer_refund_completed', 'refund_pending', -v_r.operator_deduction_cents, 'refund', v_r.id, v_r.reservation_id)
      on conflict do nothing;
    end if;

    return query select v_r.id, 'completed'::text;
  else
    update public.marketplace_refunds r
      set status = 'failed', updated_at = now()
      where r.id = v_r.id;

    -- estorno não aconteceu: devolve o valor reservado ao bucket de origem.
    if v_r.deducted_from_bucket is not null then
      insert into public.marketplace_ledger_entries (company_id, entry_type, bucket, amount_cents, reference_type, reference_id, reservation_id)
      values
        (v_r.company_id, 'customer_refund_failed', 'refund_pending', -v_r.operator_deduction_cents, 'refund', v_r.id, v_r.reservation_id),
        (v_r.company_id, 'customer_refund_failed', v_r.deducted_from_bucket, v_r.operator_deduction_cents, 'refund', v_r.id, v_r.reservation_id)
      on conflict do nothing;
    end if;

    return query select v_r.id, 'failed'::text;
  end if;
end;
$$;

revoke all on function public.finalize_marketplace_refund_internal(uuid, boolean, text) from public, anon, authenticated, service_role;

comment on function public.finalize_marketplace_refund_internal(uuid, boolean, text) is
  'Fecha o ciclo de vida de um marketplace_refunds (completed/failed) sob for update, sem sessão de operador. Sem EXECUTE para nenhum papel: só chamada por reconcile_marketplace_refund_webhook_event (0093). Replay de pedido fora de pending/processing é no-op.';

-- ----------------------------------------------------------------------------

create or replace function public.reconcile_marketplace_refund_webhook_event(
  p_payment_id uuid,
  p_provider_refund_id text,
  p_event_type text,
  p_reported_amount_cents int
) returns table (
  refund_id uuid,
  status text,
  action text
)
language plpgsql
security definer
set search_path = public
as $$
declare
  v_payment record;
  v_candidate_id uuid;
  v_candidate_status text;
  v_candidate_expected_cents int;
  v_new_id uuid;
  v_unknown_key text;
begin
  if p_event_type is null or p_event_type not in ('PAYMENT_REFUND_IN_PROGRESS', 'PAYMENT_REFUNDED', 'PAYMENT_PARTIALLY_REFUNDED', 'PAYMENT_REFUND_DENIED') then
    raise exception 'INVALID_REFUND_EVENT_TYPE';
  end if;

  select p.id, p.company_id, p.reservation_id into v_payment
    from public.payments p
    where p.id = p_payment_id;

  if not found then
    raise exception 'PAYMENT_NOT_FOUND';
  end if;

  -- Serializa com create_marketplace_refund_request (0091), que cria pedidos
  -- abertos sob esta mesma trava de reserva: uma criação em andamento termina
  -- antes da correlação (e a contagem abaixo a enxerga), e uma criação que
  -- chega depois espera esta transação. Pega ANTES de qualquer trava de linha
  -- de marketplace_refunds; só a trava da reserva (sem a de company) -- quem
  -- pega company -> reserva nunca fica esperando por esta função.
  perform pg_advisory_xact_lock(hashtext('marketplace_reservation_balance'), hashtext(v_payment.reservation_id::text));

  -- correlação 1: pedido já vinculado a este provider_refund_id.
  if p_provider_refund_id is not null then
    select r.id, r.status, r.customer_refund_cents
      into v_candidate_id, v_candidate_status, v_candidate_expected_cents
      from public.marketplace_refunds r
      where r.payment_id = p_payment_id and r.provider_refund_id = p_provider_refund_id
      order by r.created_at, r.id
      limit 1
      for update;
  end if;

  -- correlação 2 (só com provider_refund_id presente e sem vínculo exato):
  -- o pedido precisa ser o ÚNICO em aberto da cobrança inteira (regra da 0060)
  -- e ainda não ter outro provider_refund_id. Havendo outro pedido aberto --
  -- mesmo já vinculado a outro ID -- a associação não é segura e cai em
  -- manual_review. Evento sem ID nunca correlaciona (nem pelo valor).
  -- Trava os pedidos abertos antes de contar.
  if v_candidate_id is null and p_provider_refund_id is not null then
    perform 1
      from public.marketplace_refunds r
      where r.payment_id = p_payment_id and r.status in ('pending', 'processing')
      for update;

    -- refaz a correlação exata depois de esperar as travas de linha: quem
    -- gravou este id enquanto esperávamos (mark_marketplace_refund_processing,
    -- 0094, só trava a linha) já confirmou, e a nova instrução enxerga o
    -- vínculo. Sem isso o pedido sairia da regra do único aberto por já ter
    -- id e o evento cairia em manual_review.
    select r.id, r.status, r.customer_refund_cents
      into v_candidate_id, v_candidate_status, v_candidate_expected_cents
      from public.marketplace_refunds r
      where r.payment_id = p_payment_id and r.provider_refund_id = p_provider_refund_id
      order by r.created_at, r.id
      limit 1
      for update;
  end if;

  if v_candidate_id is null and p_provider_refund_id is not null then
    -- contagem e escolha na MESMA instrução (um único snapshot): o pedido
    -- escolhido é sempre o único aberto visto pela contagem.
    with open_refunds as (
      select r.id, r.status, r.customer_refund_cents, r.provider_refund_id
        from public.marketplace_refunds r
        where r.payment_id = p_payment_id
          and r.status in ('pending', 'processing')
    )
    select o.id, o.status, o.customer_refund_cents
      into v_candidate_id, v_candidate_status, v_candidate_expected_cents
      from open_refunds o
      where o.provider_refund_id is null
        and (select count(*) from open_refunds) = 1;

    if v_candidate_id is not null then
      update public.marketplace_refunds r
        set provider_refund_id = p_provider_refund_id
        where r.id = v_candidate_id and r.provider_refund_id is null;
    end if;
  end if;

  -- sem correlação confiável (inclui evento sem provider_refund_id): nunca
  -- mexe em pedido existente, saldo ou ledger; registra manual_review
  -- idempotente (mesma chave da 0060: pagamento + provider_refund_id, ou
  -- pagamento + tipo do evento quando o ID falta -- nunca o valor). Reenvio
  -- do mesmo evento reencontra a linha pela chave e devolve no_op.
  if v_candidate_id is null then
    v_unknown_key := 'unknown-refund-' || p_payment_id::text || '-' || coalesce(p_provider_refund_id, p_event_type);

    insert into public.marketplace_refunds (
      company_id, reservation_id, payment_id, customer_refund_cents, operator_deduction_cents,
      platform_fee_adjustment_cents, deducted_from_bucket, status, reason_code, cancelled_by_type,
      provider_refund_id, idempotency_key
    ) values (
      v_payment.company_id, v_payment.reservation_id, v_payment.id,
      coalesce(p_reported_amount_cents, 0), 0, 0, null, 'manual_review', 'settlement_exception', 'system',
      p_provider_refund_id, v_unknown_key
    )
    on conflict (idempotency_key) do nothing
    returning marketplace_refunds.id into v_new_id;

    if v_new_id is not null then
      return query select v_new_id, 'manual_review'::text, 'manual_review_created'::text;
      return;
    end if;

    select r.id, r.status into v_candidate_id, v_candidate_status
      from public.marketplace_refunds r where r.idempotency_key = v_unknown_key;
    return query select v_candidate_id, v_candidate_status, 'no_op'::text;
    return;
  end if;

  -- pedido já finalizado ou em manual_review: replay, no-op.
  if v_candidate_status not in ('pending', 'processing') then
    return query select v_candidate_id, v_candidate_status, 'no_op'::text;
    return;
  end if;

  if p_event_type = 'PAYMENT_REFUND_IN_PROGRESS' then
    -- não devolve dinheiro: só avança a entidade pending -> processing.
    if v_candidate_status = 'pending' then
      update public.marketplace_refunds r set status = 'processing', updated_at = now() where r.id = v_candidate_id;
    end if;
    return query select v_candidate_id, 'processing'::text, 'processing'::text;
    return;
  end if;

  if p_event_type = 'PAYMENT_REFUND_DENIED' then
    perform public.finalize_marketplace_refund_internal(v_candidate_id, false, null);
    return query select v_candidate_id, 'failed'::text, 'failed'::text;
    return;
  end if;

  -- PAYMENT_REFUNDED / PAYMENT_PARTIALLY_REFUNDED: o valor reportado precisa
  -- bater com o esperado; senão manual_review, sem finalizar.
  if p_reported_amount_cents is null or p_reported_amount_cents <> v_candidate_expected_cents then
    update public.marketplace_refunds r set status = 'manual_review', updated_at = now() where r.id = v_candidate_id;
    return query select v_candidate_id, 'manual_review'::text, 'manual_review_existing'::text;
    return;
  end if;

  perform public.finalize_marketplace_refund_internal(v_candidate_id, true, p_provider_refund_id);
  return query select v_candidate_id, 'completed'::text, 'completed'::text;
end;
$$;

revoke all on function public.reconcile_marketplace_refund_webhook_event(uuid, text, text, int) from public, anon, authenticated;
grant execute on function public.reconcile_marketplace_refund_webhook_event(uuid, text, text, int) to service_role;

comment on function public.reconcile_marketplace_refund_webhook_event(uuid, text, text, int) is
  'Ponto único de correlação dos eventos de estorno do Asaas contra marketplace_refunds (0060, refeita na 0093). Correlação por payment_id + provider_refund_id; evento sem provider_refund_id nunca correlaciona (o valor não substitui o ID). Sem correlação confiável, provider_refund_id divergente ou valor divergente: manual_review, nunca mexe em saldo. Finaliza via finalize_marketplace_refund_internal sob for update; replay de pedido finalizado é no_op.';

-- ----------------------------------------------------------------------------

create or replace function public.complete_marketplace_refund_request(
  p_refund_id uuid,
  p_succeeded boolean,
  p_provider_refund_id text
) returns table (id uuid, status text)
language plpgsql
security definer
set search_path = public
as $$
begin
  -- 0093: estorno só é concluído pela confirmação do provider (webhook).
  raise exception 'FORBIDDEN';
end;
$$;

revoke all on function public.complete_marketplace_refund_request(uuid, boolean, text) from public, anon, authenticated, service_role;

comment on function public.complete_marketplace_refund_request(uuid, boolean, text) is
  'Desativada na 0093: sem EXECUTE para nenhum papel e sempre FORBIDDEN. A finalização de estorno é feita só pelo webhook (reconcile_marketplace_refund_webhook_event -> finalize_marketplace_refund_internal).';
