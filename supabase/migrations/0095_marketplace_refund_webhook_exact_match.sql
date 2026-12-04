-- ============================================================================
-- 0095 -- reconcile_marketplace_refund_webhook_event: só vínculo exato.
--
-- Aplicada SÓ em Supabase local descartável (Docker), com dados fictícios.
-- Nunca aplicada em ambiente remoto. pgTAP correspondente:
-- supabase/tests/database/marketplace_refund_webhook_exact.test.sql.
-- Não edita a 0093 nem a 0094: substitui só esta função.
--
-- Problemas da versão da 0093 (confirmados no laboratório local, pgTAP RED):
--  1. Sem vínculo exato, a correlação 2 gravava no pedido o ID que chegou no
--     webhook quando ele era o único aberto da cobrança e ainda não tinha ID.
--     Entre o POST /refund no Asaas e a 0094 gravar o ID devolvido (Y), um
--     webhook com outro ID (X) era adotado: REFUNDED/PARTIALLY_REFUNDED com o
--     valor exato concluía o pedido, DENIED o falhava e devolvia o saldo,
--     IN_PROGRESS o avançava; depois a 0094 com Y via outro ID gravado e o
--     webhook legítimo de Y nunca concluía o pedido.
--  2. As buscas por ID também enxergavam os registros auxiliares de revisão
--     criados pelo próprio webhook (system/settlement_exception). Um registro
--     de Y mais antigo que o pedido era escolhido no lugar do pedido real e o
--     evento virava no_op.
--  3. ID vazio ou só com espaços era tratado como um ID (e podia ser vinculado).
--  4. Com a chave de revisão já ocupada (chave global, escolhida pelo cliente
--     na criação de pedidos), o registro existente era devolvido como no_op
--     sem conferir de quem era -- a rota respondia 200 sem revisão salva.
--
-- Decisões (opção A, aprovada):
--  - Concilia só com vínculo exato: pedido REAL do mesmo pagamento com o mesmo
--    provider_refund_id. Quem grava o ID no pedido é a 0094 (que conhece o ID
--    devolvido pelo Asaas); o webhook nunca vincula -- nem pelo valor, nem por
--    haver um único pedido aberto.
--  - Registro auxiliar de revisão = cancelled_by_type 'system' + reason_code
--    'settlement_exception' (só 0059/0060/0093/0095 criam; pedidos reais
--    nascem operator/admin com motivos da lista fechada da 0091). As buscas por
--    ID ignoram esses registros, nunca os pedidos reais (inclusive em
--    manual_review, finalizados ou de outro status).
--  - Mantida a segunda busca exata depois de travar os pedidos abertos da
--    cobrança: enxerga o ID que a 0094 confirmou enquanto o webhook esperava.
--  - Sem vínculo: registro de revisão idempotente (mesma chave da 0060), sem
--    tocar em pedidos, saldo ou lançamentos. Um registro existente com a chave
--    só conta se for auxiliar do mesmo pagamento, empresa e ID; senão
--    REFUND_REVIEW_KEY_CONFLICT (a rota responde 5xx, nunca 200).
--  - Resultado final (completed/failed) com vínculo exato -- inclusive no
--    reenvio de um evento compatível para pedido real já finalizado
--    (REFUNDED/PARTIALLY_REFUNDED sobre completed, DENIED sobre failed, ambos
--    com o valor informado igual ao esperado) -- encerra na mesma transação só os
--    alertas auxiliares do mesmo id, pagamento e empresa, com o estado final do
--    pedido (achado 1 da revisão Codex: alerta remanescente bloqueava saques,
--    0056, e a liberação da reserva, 0055, depois de o pedido real concluir).
--    A linha é preservada; sem lançamento. Outras revisões continuam abertas.
--    PAYMENT_REFUND_IN_PROGRESS nunca encerra alerta: antes da finalização só
--    avança pending -> processing; atrasado (pedido já finalizado, vínculo
--    exato) é no_op. No reenvio, evento contraditório ou com valor divergente
--    ou ausente também é no_op puro: o valor do payload de estorno do Asaas
--    não está confirmado (ADR 0007), então ausência não é presumida.
--  - Mesma assinatura, retorno, SECURITY DEFINER, search_path, trava de
--    reserva e grants (só service_role). Webhook adiantado com o ID certo vira
--    revisão manual (sem conclusão automática) -- custo aceito da opção A.
-- ============================================================================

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
  v_ref text;
  v_candidate_id uuid;
  v_candidate_status text;
  v_candidate_expected_cents int;
  v_new_id uuid;
  v_unknown_key text;
  v_review record;
  v_final text;
begin
  if p_event_type is null or p_event_type not in ('PAYMENT_REFUND_IN_PROGRESS', 'PAYMENT_REFUNDED', 'PAYMENT_PARTIALLY_REFUNDED', 'PAYMENT_REFUND_DENIED') then
    raise exception 'INVALID_REFUND_EVENT_TYPE';
  end if;

  -- ID vazio ou só com espaços conta como ausente.
  v_ref := case when p_provider_refund_id is null or btrim(p_provider_refund_id) = '' then null else p_provider_refund_id end;

  select p.id, p.company_id, p.reservation_id into v_payment
    from public.payments p
    where p.id = p_payment_id;

  if not found then
    raise exception 'PAYMENT_NOT_FOUND';
  end if;

  -- mesma trava de reserva da 0093 (serializa com a criação de pedidos, 0091),
  -- antes de qualquer trava de linha de marketplace_refunds.
  perform pg_advisory_xact_lock(hashtext('marketplace_reservation_balance'), hashtext(v_payment.reservation_id::text));

  if v_ref is not null then
    -- vínculo exato: pedido REAL deste pagamento com este ID (registros
    -- auxiliares de revisão nunca são candidatos).
    select r.id, r.status, r.customer_refund_cents
      into v_candidate_id, v_candidate_status, v_candidate_expected_cents
      from public.marketplace_refunds r
      where r.payment_id = p_payment_id and r.provider_refund_id = v_ref
        and not (r.cancelled_by_type = 'system' and r.reason_code = 'settlement_exception')
      order by r.created_at, r.id
      limit 1
      for update;

    if v_candidate_id is null then
      -- espera quem estiver gravando um ID num pedido aberto desta cobrança
      -- (0094 trava só a linha) e refaz a busca exata, que passa a enxergar o
      -- vínculo confirmado. Nada é gravado aqui.
      perform 1
        from public.marketplace_refunds r
        where r.payment_id = p_payment_id and r.status in ('pending', 'processing')
        for update;

      select r.id, r.status, r.customer_refund_cents
        into v_candidate_id, v_candidate_status, v_candidate_expected_cents
        from public.marketplace_refunds r
        where r.payment_id = p_payment_id and r.provider_refund_id = v_ref
          and not (r.cancelled_by_type = 'system' and r.reason_code = 'settlement_exception')
        order by r.created_at, r.id
        limit 1
        for update;
    end if;
  end if;

  -- sem vínculo exato (inclui evento sem ID): registro de revisão idempotente;
  -- nunca mexe em pedido existente, saldo ou ledger.
  if v_candidate_id is null then
    v_unknown_key := 'unknown-refund-' || p_payment_id::text || '-' || coalesce(v_ref, p_event_type);

    insert into public.marketplace_refunds (
      company_id, reservation_id, payment_id, customer_refund_cents, operator_deduction_cents,
      platform_fee_adjustment_cents, deducted_from_bucket, status, reason_code, cancelled_by_type,
      provider_refund_id, idempotency_key
    ) values (
      v_payment.company_id, v_payment.reservation_id, v_payment.id,
      coalesce(p_reported_amount_cents, 0), 0, 0, null, 'manual_review', 'settlement_exception', 'system',
      v_ref, v_unknown_key
    )
    on conflict (idempotency_key) do nothing
    returning marketplace_refunds.id into v_new_id;

    if v_new_id is not null then
      return query select v_new_id, 'manual_review'::text, 'manual_review_created'::text;
      return;
    end if;

    -- a chave já existe: só é "revisão já salva" se o registro for auxiliar
    -- deste pagamento, desta empresa e deste ID.
    select r.id, r.status, r.payment_id, r.company_id, r.provider_refund_id, r.cancelled_by_type, r.reason_code
      into v_review
      from public.marketplace_refunds r
      where r.idempotency_key = v_unknown_key;

    if not found
       or v_review.payment_id is distinct from p_payment_id
       or v_review.company_id is distinct from v_payment.company_id
       or v_review.provider_refund_id is distinct from v_ref
       or v_review.cancelled_by_type is distinct from 'system'
       or v_review.reason_code is distinct from 'settlement_exception' then
      raise exception 'REFUND_REVIEW_KEY_CONFLICT';
    end if;

    return query select v_review.id, v_review.status, 'no_op'::text;
    return;
  end if;

  -- pedido já finalizado ou em manual_review: replay, no-op no pedido real.
  -- O reenvio só encerra alertas antigos do mesmo id (de forma idempotente)
  -- quando o evento é COMPATÍVEL com o desfecho gravado e o valor informado é
  -- o esperado: REFUNDED/PARTIALLY_REFUNDED com pedido completed, ou DENIED
  -- com pedido failed. Valor ausente não é presumido (o contrato do payload de
  -- estorno do Asaas não está confirmado): não encerra. Evento contraditório,
  -- valor divergente ou IN_PROGRESS atrasado: no_op puro -- não encerra
  -- alerta, não altera o pedido, o saldo nem os lançamentos.
  if v_candidate_status not in ('pending', 'processing') then
    if p_reported_amount_cents is not null
       and p_reported_amount_cents = v_candidate_expected_cents
       and ((v_candidate_status = 'completed' and p_event_type in ('PAYMENT_REFUNDED', 'PAYMENT_PARTIALLY_REFUNDED'))
            or (v_candidate_status = 'failed' and p_event_type = 'PAYMENT_REFUND_DENIED')) then
      v_final := v_candidate_status;
    end if;
  elsif p_event_type = 'PAYMENT_REFUND_IN_PROGRESS' then
    -- não devolve dinheiro: só avança a entidade pending -> processing.
    if v_candidate_status = 'pending' then
      update public.marketplace_refunds r set status = 'processing', updated_at = now() where r.id = v_candidate_id;
    end if;
    return query select v_candidate_id, 'processing'::text, 'processing'::text;
    return;
  elsif p_event_type = 'PAYMENT_REFUND_DENIED' then
    perform public.finalize_marketplace_refund_internal(v_candidate_id, false, null);
    v_final := 'failed';
  elsif p_reported_amount_cents is null or p_reported_amount_cents <> v_candidate_expected_cents then
    -- PAYMENT_REFUNDED / PAYMENT_PARTIALLY_REFUNDED: o valor reportado precisa
    -- bater com o esperado; senão manual_review, sem finalizar (não é final:
    -- nenhum alerta é encerrado).
    update public.marketplace_refunds r set status = 'manual_review', updated_at = now() where r.id = v_candidate_id;
    return query select v_candidate_id, 'manual_review'::text, 'manual_review_existing'::text;
    return;
  else
    perform public.finalize_marketplace_refund_internal(v_candidate_id, true, v_ref);
    v_final := 'completed';
  end if;

  -- Resultado final com vínculo exato: encerra, na mesma transação, só os
  -- alertas auxiliares criados pelo webhook (system/settlement_exception,
  -- ainda em manual_review) da MESMA empresa, do MESMO pagamento e do MESMO
  -- id não vazio, com o estado final do pedido real. A linha fica (histórico:
  -- id, chave, valor informado, created_at); só status/updated_at mudam. Sem
  -- lançamento (alerta nunca tem bucket nem ledger; não há gatilho na
  -- tabela). Pedidos reais, alertas sem id ou com outro id, de outro pagamento
  -- ou empresa continuam abertos e mantêm os bloqueios de saque (0056) e de
  -- liberação da reserva (0055).
  if v_final is not null and v_ref is not null then
    update public.marketplace_refunds a
      set status = v_final, updated_at = now()
      where a.company_id = v_payment.company_id
        and a.payment_id = p_payment_id
        and a.provider_refund_id = v_ref
        and a.cancelled_by_type = 'system'
        and a.reason_code = 'settlement_exception'
        and a.status = 'manual_review'
        and a.deducted_from_bucket is null
        and a.id <> v_candidate_id;
  end if;

  if v_candidate_status not in ('pending', 'processing') then
    return query select v_candidate_id, v_candidate_status, 'no_op'::text;
  else
    return query select v_candidate_id, v_final, v_final;
  end if;
end;
$$;

revoke all on function public.reconcile_marketplace_refund_webhook_event(uuid, text, text, int) from public, anon, authenticated;
grant execute on function public.reconcile_marketplace_refund_webhook_event(uuid, text, text, int) to service_role;

comment on function public.reconcile_marketplace_refund_webhook_event(uuid, text, text, int) is
  'Ponto único de correlação dos eventos de estorno do Asaas contra marketplace_refunds (0060, refeita na 0093 e na 0095). Só concilia por vínculo exato: pedido real do mesmo pagamento com o mesmo provider_refund_id (gravado pela 0094); o webhook nunca vincula ID por conta própria, nem pelo valor nem por único pedido aberto. Buscas por ID ignoram os registros auxiliares de revisão (system/settlement_exception). ID vazio ou só com espaços conta como ausente. Sem vínculo: registro de revisão idempotente, sem tocar em pedidos, saldo ou ledger; chave ocupada por outro registro: REFUND_REVIEW_KEY_CONFLICT. Resultado final por vínculo exato encerra só os alertas auxiliares do mesmo id, pagamento e empresa com o mesmo estado final, sem lançamento; no reenvio para pedido já finalizado, só evento compatível (REFUNDED/PARTIALLY_REFUNDED sobre completed, DENIED sobre failed) com valor informado igual ao esperado encerra; contraditório, valor divergente ou ausente e IN_PROGRESS atrasado são no_op puro. Finaliza via finalize_marketplace_refund_internal sob for update; replay de pedido finalizado é no_op.';
