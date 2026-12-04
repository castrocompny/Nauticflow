-- ============================================================================
-- 0094 -- mark_marketplace_refund_processing: colunas qualificadas e id
-- divergente sem rebaixar pedido finalizado.
--
-- Aplicada SÓ em Supabase local descartável (Docker), com dados fictícios.
-- Nunca aplicada em ambiente remoto. pgTAP correspondente:
-- supabase/tests/database/marketplace_refund_processing.test.sql.
--
-- Problemas (confirmados no laboratório local, pgTAP RED):
--  1. A versão da 0062 usa `id`, `status`, `provider_refund_id` sem
--     qualificar, com os mesmos nomes dos parâmetros OUT de `returns table`.
--     Com plpgsql.variable_conflict=error (padrão) TODA chamada falha com
--     "column reference \"id\" is ambiguous" antes de travar ou gravar. A
--     server action (src/app/(app)/reservas/[id]/refund-provider-actions.ts)
--     chama esta função depois que o provider já aceitou o estorno, então o
--     id nunca era registrado. Mesma classe de defeito das 0089/0093.
--  2. Mascarado por (1): id divergente levava QUALQUER pedido a
--     manual_review, inclusive completed/failed -- rebaixava um estorno já
--     finalizado (reproduzido no RED intermediário só com as colunas
--     qualificadas).
--
-- Decisões (mesma regra registrada para a 0088, perdida -- ver TASKS.md e
-- docs/adr/0007):
--  - Colunas qualificadas; mesma assinatura, retorno, SECURITY DEFINER,
--    search_path e grants (só service_role) da 0061/0062.
--  - Mesmo id já gravado: devolve o estado atual, sem update (repetição sem
--    efeito).
--  - Id divergente: só pedido em aberto (pending/processing) vai para
--    manual_review, preservando o id antigo; pedido finalizado devolve o
--    estado real, sem alteração. Nunca sobrescreve o id.
--  - Sem trava de reserva nesta rodada (decisão separada); 0062 e 0093 não
--    são editadas.
-- ============================================================================

create or replace function public.mark_marketplace_refund_processing(
  p_refund_id uuid,
  p_provider_refund_id text
) returns table (id uuid, status text, provider_refund_id text)
language plpgsql
security definer
set search_path = public
as $$
declare
  v_r record;
begin
  if p_provider_refund_id is null or length(btrim(p_provider_refund_id)) = 0 then
    raise exception 'INVALID_PROVIDER_REFUND_ID';
  end if;

  select r.id, r.status, r.provider_refund_id into v_r
    from public.marketplace_refunds r
    where r.id = p_refund_id
    for update;

  if not found then
    raise exception 'REFUND_NOT_FOUND';
  end if;

  -- repetição com o mesmo id: devolve o estado atual, sem efeito.
  if v_r.provider_refund_id = p_provider_refund_id then
    return query select v_r.id, v_r.status, v_r.provider_refund_id;
    return;
  end if;

  -- id divergente do já gravado: estado anômalo. Só pedido em aberto vai
  -- para manual_review (RETURN normal, nunca exception -- ver 0062); pedido
  -- finalizado devolve o estado real, sem regredir.
  if v_r.provider_refund_id is not null then
    if v_r.status not in ('pending', 'processing') then
      return query select v_r.id, v_r.status, v_r.provider_refund_id;
      return;
    end if;
    update public.marketplace_refunds r set status = 'manual_review', updated_at = now() where r.id = p_refund_id;
    return query select v_r.id, 'manual_review'::text, v_r.provider_refund_id;
    return;
  end if;

  if v_r.status <> 'pending' then
    raise exception 'REFUND_NOT_PENDING';
  end if;

  update public.marketplace_refunds r
    set status = 'processing', provider_refund_id = p_provider_refund_id, updated_at = now()
    where r.id = p_refund_id;

  return query select p_refund_id, 'processing'::text, p_provider_refund_id;
end;
$$;

revoke all on function public.mark_marketplace_refund_processing(uuid, text) from public, anon, authenticated;
grant execute on function public.mark_marketplace_refund_processing(uuid, text) to service_role;

comment on function public.mark_marketplace_refund_processing(uuid, text) is
  'Persiste provider_refund_id logo após POST /payments/{id}/refund responder com sucesso -- pending -> processing. Nunca completed aqui; webhook (reconcile_marketplace_refund_webhook_event) é a autoridade final. Mesmo id: devolve o estado atual, sem efeito. Id divergente: pedido em aberto vai para manual_review (RETURN normal, nunca exception), pedido finalizado devolve o estado real; o id gravado nunca é sobrescrito. Colunas qualificadas na 0094.';
