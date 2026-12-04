#!/usr/bin/env bash
# Corrida entre mark_marketplace_refund_processing (0094) e
# reconcile_marketplace_refund_webhook_event (0093) com o MESMO
# provider_refund_id -- duas sessões psql reais, funções reais, como
# service_role. SÓ no laboratório Supabase LOCAL e DESCARTÁVEL deste projeto,
# com dados fictícios.
#
# Modos:
#   --preflight  só leitura: confirma daemon Docker local, o container (fixado
#                pelo ID) e o PostgreSQL do laboratório, a declaração
#                NF_RACE_LAB_DISPOSABLE=1 e que o banco não tem dados a preservar;
#                recusa (rc 2) se não conseguir confirmar.
#   (padrão)     preflight + execução dos cenários (exige
#                NF_RACE_LAB_DISPOSABLE=1 e um laboratório novo, vazio).
#
# Rode SÓ num laboratório novo e descartável, criado para este teste. O
# preflight não comprova que um banco existente pode ser apagado: ele só
# confere um conjunto de tabelas e recusa se encontrar dados nelas. Este
# script não apaga nem reseta nada; decidir que um stack existente é
# descartável é responsabilidade de quem roda, fora do script.
#
# Destino fixado: toda chamada docker usa `--context <contexto validado>` e
# GNU timeout (DOCKER_HOST não pode estar definido); docker exec usa o ID do
# container inspecionado; o psql roda dentro do container
# `supabase_db_<project_id>` pelo socket local (`-h /var/run/postgresql -d
# postgres`) com as variáveis PG* de conexão removidas; o banco precisa
# responder por socket (inet_server_addr() nulo), em read committed. O container
# precisa ser da imagem supabase/postgres, com as etiquetas do Supabase CLI deste
# projeto e deste diretório.
#
# Sincronização (determinística, sem depender de tempo): a sessão 1 executa a
# operação e fica parada num portão (race_lab.gate) com a transação aberta. A
# sessão 2 é iniciada e o portão só é aberto depois de comprovar, pelos pids
# DESTA execução, que:
#   - R1-R4: a sessão 2 espera a trava `transactionid` do xid da sessão 1
#     (registrada em pg_locks);
#   - R0 (controle): a sessão 2 conectou, terminou e saiu com rc 0 enquanto a
#     sessão 1 continuava no portão.
# Se uma comprovação falha, o portão é aberto só para encerrar o cenário, que
# fica reprovado. Limites: lock_timeout 20s e statement_timeout 45s em todas as
# sessões; portão 30s; 60s por processo. Os códigos de saída de todos os
# processos são conferidos.
# Limpeza na saída (inclusive TERM/INT): tenta encerrar as sessões desta
# execução e os processos em segundo plano e imprime o que contou (linha
# "# limpeza: ..."; falha se a contagem não for 0). Limitação: a limpeza de
# processos é tentativa, não comprovada -- as sessões são contadas antes de
# encerrar os processos, o `ps` sem -W não vê processos nativos do Windows, o
# `wait` final não tem prazo e não está provado que o psql dentro do container
# termina quando o cliente docker é morto.
#
#   R1-R3: a 0094 gravou o id (sem commit) x webhook REFUNDED / IN_PROGRESS /
#          DENIED do mesmo id. Verifica retorno, pedidos e lançamentos da
#          reserva inteira.
#   R4:    webhook REFUNDED conclui (sem commit) x 0094 com o mesmo id; depois
#          reenvio do webhook e nova chamada da 0094. Compara estado do pedido e
#          lançamentos da reserva antes e depois de cada passo; prova que a 0094
#          concorrente não gravou (updated_at = início da transação do webhook).
#   C1:    controle -- chamada inválida tem de sair com rc != 0.
#
# Uso (Bash, na raiz do repositório, num laboratório novo; pare se o preflight
# não terminar com "preflight ok"):
#   NF_RACE_LAB_DISPOSABLE=1 bash supabase/tests/offline/race-0094-0093-refund-id.sh --preflight &&
#   NF_RACE_LAB_DISPOSABLE=1 bash supabase/tests/offline/race-0094-0093-refund-id.sh
# NF_RACE_DOCKER_TIMEOUT: segundos, só dígitos, diferente de zero (0, 00... são
# recusados).
# Saída: rc 0 só com todas as verificações ok; rc 1 com falha; rc 2 recusa.
# Os dados fictícios e o schema race_lab PERMANECEM no laboratório: depois da
# execução ele está sujo e não serve para outro teste; descarte-o.
set -u
export MSYS_NO_PATHCONV=1
MODE=run; [ "${1:-}" = --preflight ] && MODE=preflight
refuse() { echo "RECUSADO: $1" >&2; exit 2; }

# ---- guardas: Docker local, contexto fixo, chamadas com limite de tempo ----------------
[ -z "${DOCKER_HOST+x}" ] || refuse "DOCKER_HOST definido ('${DOCKER_HOST}'); só o contexto Docker local é aceito"
timeout --version 2>/dev/null | grep -q 'GNU coreutils' || refuse "GNU timeout não encontrado (necessário para limitar as chamadas docker)"
DT=${NF_RACE_DOCKER_TIMEOUT:-20}; PROC_T=75
# só dígitos e diferente de zero em qualquer grafia (0, 00, 000...): para o GNU
# timeout, zero desliga o limite. Comparação textual, sem aritmética.
case "$DT" in ''|*[!0-9]*) refuse "NF_RACE_DOCKER_TIMEOUT inválido: $DT" ;; esac
case "$DT" in *[1-9]*) ;; *) refuse "NF_RACE_DOCKER_TIMEOUT inválido: $DT (zero desliga o limite)" ;; esac
if [ -n "${NF_RACE_DOCKER_CONTEXT:-}" ]; then CTX=$NF_RACE_DOCKER_CONTEXT
else CTX=$(timeout -k 5 "$DT" docker context show 2>/dev/null) || refuse "não foi possível ler o contexto Docker em ${DT}s"; fi
[ -n "$CTX" ] || refuse "contexto Docker vazio"
unset DOCKER_CONTEXT
# D [--t segundos] args -> docker com --context fixo e limite de tempo (rc 124/137 ao estourar)
D() { local t=$DT; if [ "${1:-}" = --t ]; then t=$2; shift 2; fi; timeout -k 5 "$t" docker --context "$CTX" "$@"; }
ENDPOINT=$(D context inspect "$CTX" --format '{{.Endpoints.docker.Host}}' 2>/dev/null) || refuse "não foi possível inspecionar o contexto $CTX em ${DT}s"
case "$ENDPOINT" in npipe://*|unix://*) ;; *) refuse "contexto Docker $CTX não é local: $ENDPOINT" ;; esac

# ---- guardas: container do laboratório deste projeto, fixado pelo ID ------------------
REPO=$(cd "$(dirname "$0")/../../.." && pwd)
PROJECT=$(sed -n 's/^project_id *= *"\(.*\)"/\1/p' "$REPO/supabase/config.toml" | head -1)
[ -n "$PROJECT" ] || refuse "project_id não encontrado em supabase/config.toml"
DB="supabase_db_$PROJECT"
INFO=$(D inspect --type container "$DB" --format '{{.Id}}|{{.Name}}|{{.State.Running}}|{{.Config.Image}}|{{index .Config.Labels "com.supabase.cli.project"}}|{{index .Config.Labels "com.supabase.cli.workdir"}}' 2>/dev/null) || refuse "container $DB não encontrado no contexto $CTX em ${DT}s (rode supabase start)"
IFS='|' read -r CID CNAME RUNNING IMAGE LABEL WORKDIR <<EOF
$INFO
EOF
[[ "$CID" =~ ^[0-9a-f]{64}$ ]] || refuse "ID de container inválido: $CID"
[ "$CNAME" = "/$DB" ] || refuse "container inspecionado tem outro nome: $CNAME"
[ "$RUNNING" = true ] || refuse "container $DB não está em execução"
[[ "$IMAGE" =~ ^(public\.ecr\.aws/)?supabase/postgres:[0-9A-Za-z._-]+$ ]] || refuse "container $DB não é da imagem supabase/postgres: $IMAGE"
[ "$LABEL" = "$PROJECT" ] || refuse "container $DB não pertence ao projeto Supabase local $PROJECT"
if command -v cygpath >/dev/null 2>&1; then # Windows: caminho nativo, sem distinção de caixa
  norm() { printf '%s' "$1" | tr '\\' '/' | tr '[:upper:]' '[:lower:]' | sed 's:/*$::'; }; REPO_NATIVE=$(cygpath -w "$REPO")
else norm() { printf '%s' "$1" | sed 's:/*$::'; }; REPO_NATIVE=$REPO; fi
[ "$(norm "$WORKDIR")" = "$(norm "$REPO_NATIVE")" ] || refuse "container $DB foi criado para outro diretório: $WORKDIR"

# ---- guardas: PostgreSQL do container (pelo ID), socket local -------------------------
PSQL_BASE() { # appname -> psql no container $CID, socket local, PG* removidas; limite ${PT:-$DT}s
  D --t "${PT:-$DT}" exec -i "$CID" env -u PGSERVICE -u PGSERVICEFILE -u PGHOST -u PGHOSTADDR -u PGPORT -u PGDATABASE -u PGUSER -u PGOPTIONS \
    PGAPPNAME="$1" psql -h /var/run/postgresql -p 5432 -U postgres -d postgres -X -q -t -A -v ON_ERROR_STOP=1; }
Q() { printf "set statement_timeout = '10s';\n%s\n" "$1" | PSQL_BASE race_probe; }
IDENT=$(Q "select (inet_server_addr() is null)::text||'|'||current_database()||'|'||current_setting('default_transaction_isolation')||'|'||(select system_identifier from pg_control_system())::text") || refuse "não foi possível consultar o PostgreSQL do container $DB em ${DT}s"
IFS='|' read -r BY_SOCKET DBNAME ISO SYSID <<EOF
$IDENT
EOF
[ "$BY_SOCKET" = true ] || refuse "a conexão não é pelo socket local do container"
[ "$DBNAME" = postgres ] || refuse "banco inesperado: $DBNAME"
[ "$ISO" = "read committed" ] || refuse "isolamento padrão não é read committed: $ISO (o portão depende dele)"
[ "$(Q "select count(*) from supabase_migrations.schema_migrations where version in ('0093','0094')")" = 2 ] || refuse "0093 e 0094 não estão aplicadas neste banco"
echo "# destino: contexto=$CTX endpoint=$ENDPOINT container=$DB id=${CID:0:12} imagem=$IMAGE workdir=$WORKDIR banco=$DBNAME socket=sim isolamento=$ISO system_identifier=$SYSID"

# ---- guardas: laboratório declarado descartável e sem dados a preservar (os dois modos) --
[ "${NF_RACE_LAB_DISPOSABLE:-}" = 1 ] || refuse "defina NF_RACE_LAB_DISPOSABLE=1 para declarar que o banco é o laboratório local descartável"
DATA=$(Q "select (select count(*) from public.companies) + (select count(*) from public.clients) + (select count(*) from public.reservations) + (select count(*) from public.payments) + (select count(*) from public.marketplace_refunds) + (select count(*) from public.marketplace_ledger_entries) + (select count(*) from auth.users) + (select count(*) from pg_namespace where nspname = 'race_lab')") || refuse "não foi possível confirmar que o banco não tem dados a preservar"
case "$DATA" in ''|*[!0-9]*) refuse "contagem de dados ilegível: '$DATA'" ;; esac
[ "$DATA" = 0 ] || refuse "o banco tem $DATA linhas de dados (empresas, clientes, reservas, pagamentos, estornos, lançamentos, usuários ou race_lab): não é um laboratório novo e vazio; nada foi alterado"
if [ "$MODE" = preflight ]; then echo "# preflight ok: laboratório local, sem dados; nada foi gravado"; exit 0; fi

# ---- utilitários -------------------------------------------------------------------
RUN="race$(date +%s)$$"
PASS=0; FAILN=0; WORK=$(mktemp -d); GATES=""; BGPIDS=""
check() { if [ "$2" = "$3" ]; then echo "ok   - $1"; PASS=$((PASS+1)); else echo "FAIL - $1 (have: $2 | want: $3)"; FAILN=$((FAILN+1)); fi; }
poll() { # condição décimos -> prazo total em segundos ($2/10), cada sondagem limitada por DT
  local end=$((SECONDS + ($2 + 9) / 10)); while [ $SECONDS -le $end ]; do [ "$(Q "$1")" = 1 ] && return 0; sleep 0.1; done; return 1; }
open_gate() { Q "insert into race_lab.gate values ('$1') on conflict do nothing" >/dev/null; }
descendants() { # processos em segundo plano desta execução (e seus filhos) ainda vivos
  [ -n "$BGPIDS" ] || return 0
  ps -ef 2>/dev/null | awk -v roots="$BGPIDS" 'NR>1 {pp[$2]=$3; alive[$2]=1}
    END {n=split(roots, q, " "); while (n) {p=q[n--]; if (p in alive) print p; for (c in pp) if (pp[c]==p) q[++n]=c}}' | sort -u; }
cleanup() {
  local rc=$? g i left="?" procs
  trap - EXIT INT TERM
  for g in $GATES; do open_gate "$g" 2>/dev/null; done
  for i in $(seq 1 25); do # encerra e confirma: nenhuma sessão desta execução no banco
    left=$(Q "select count(*) from pg_stat_activity where application_name like '${RUN}\_%' and pid <> pg_backend_pid()" 2>/dev/null) || left="?"
    [ "$left" = 0 ] && break
    Q "select count(*) filter (where pg_terminate_backend(pid)) from pg_stat_activity where application_name like '${RUN}\_%' and pid <> pg_backend_pid()" >/dev/null 2>&1
    sleep 0.2
  done
  for i in $(seq 1 50); do [ -z "$(jobs -pr)" ] && break; sleep 0.2; done # jobs terminam sozinhos sem a sessão
  for p in $(jobs -pr) $(descendants); do kill "$p" 2>/dev/null; done
  wait 2>/dev/null
  procs=$(descendants | grep -c .)
  echo "# limpeza: sessões desta execução restantes=$left processos locais restantes=$procs"
  if [ "$left" != 0 ] || [ "$procs" != 0 ]; then echo "FAIL - limpeza incompleta" >&2; [ "$rc" = 0 ] && rc=1; fi
  rm -rf "$WORK"; exit "$rc"
}
trap cleanup EXIT; trap 'exit 143' TERM; trap 'exit 130' INT
run_bg() { # appname sql -> $WORK/<appname>.{out,rc}; processo limitado a PROC_T
  ( printf '%s' "$2" | PT=$PROC_T PSQL_BASE "$1" > "$WORK/$1.out" 2>&1; echo $? > "$WORK/$1.rc" ) & BGPIDS="$BGPIDS $!"; }
wait_proc() { # pid appname décimos -> 0 terminou; 1 estourou o limite (sessão e processo encerrados)
  local i; for i in $(seq 1 "$3"); do kill -0 "$1" 2>/dev/null || { wait "$1" 2>/dev/null; return 0; }; sleep 0.1; done
  Q "select count(pg_terminate_backend(pid)) from pg_stat_activity where application_name = '$2'" >/dev/null 2>&1
  kill "$1" 2>/dev/null; wait "$1" 2>/dev/null; return 1; }
rc_of() { [ -s "$WORK/$1.rc" ] && cat "$WORK/$1.rc" || echo "sem-rc"; }
out() { head -1 "$WORK/$1.out"; }
pid_of() { Q "select coalesce(string_agg(pid::text, ','), '') from pg_stat_activity where application_name = '$1'"; }

C=94940000-0000-4000-8000-00000000000a
id() { echo "94940000-0000-4000-8000-0000000$1$2"; } # 001 reserva / 002 pagamento / 003 pedido + sufixo hex

Q "create schema race_lab; create table race_lab.gate (k text primary key);
insert into public.companies (id, name) values ('$C', 'Corrida 0094 x 0093');
insert into public.vessels (id, company_id, name, type, official_capacity) values ('94940000-0000-4000-8000-0000000000fa', '$C', 'Escuna R', 'escuna', 50);
insert into public.tours (id, company_id, name, slug, active) values ('94940000-0000-4000-8000-0000000000ea', '$C', 'Passeio R', 'corrida-0094-0093', true);
insert into public.departures (id, company_id, tour_id, vessel_id, departs_at, capacity, status) values ('94940000-0000-4000-8000-0000000000da', '$C', '94940000-0000-4000-8000-0000000000ea', '94940000-0000-4000-8000-0000000000fa', now() + interval '60 days', 40, 'agendada');
insert into public.clients (id, company_id, name) values ('94940000-0000-4000-8000-0000000000ca', '$C', 'Cliente R');" >/dev/null || exit 2
for s in a0 a1 a2 a3 a4 a5; do
Q "insert into public.reservations (id, company_id, departure_id, client_id, people_count, total_cents, status, source) values ('$(id 001 $s)', '$C', '94940000-0000-4000-8000-0000000000da', '94940000-0000-4000-8000-0000000000ca', 1, 15000, 'confirmada', 'manual');
insert into public.payments (id, company_id, reservation_id, status, amount_cents) values ('$(id 002 $s)', '$C', '$(id 001 $s)', 'paid', 15000);
insert into public.marketplace_refunds (id, company_id, reservation_id, payment_id, customer_refund_cents, operator_deduction_cents, platform_fee_adjustment_cents, deducted_from_bucket, status, reason_code, cancelled_by_type, idempotency_key)
  values ('$(id 003 $s)', '$C', '$(id 001 $s)', '$(id 002 $s)', 15000, 13000, 2000, 'blocked', 'pending', 'operator_cancellation', 'operator', 'corrida-0094-0093-$s');
insert into public.marketplace_ledger_entries (company_id, entry_type, bucket, amount_cents, reference_type, reference_id, reservation_id) values
  ('$C', 'operator_blocked', 'blocked', 13000, 'payment', '$(id 002 $s)', '$(id 001 $s)'),
  ('$C', 'customer_refund_reserved', 'blocked', -13000, 'refund', '$(id 003 $s)', '$(id 001 $s)'),
  ('$C', 'customer_refund_reserved', 'refund_pending', 13000, 'refund', '$(id 003 $s)', '$(id 001 $s)');" >/dev/null || { echo "setup $s falhou"; exit 2; }
done

# ---- SQL das sessões -------------------------------------------------------------
LIMITS="set lock_timeout = '20s';\nset statement_timeout = '45s';\n"
gate_wait() { # sessão 1 parada até o portão abrir (no máx. 30s), depois confirma
  printf "reset role;\ndo \$\$ declare t0 timestamptz := clock_timestamp(); begin\n  while not exists (select 1 from race_lab.gate g where g.k = '%s') loop\n    if clock_timestamp() - t0 > interval '30 seconds' then raise exception 'RACE_GATE_TIMEOUT'; end if;\n    perform pg_sleep(0.05);\n  end loop;\nend \$\$;\ncommit;\n" "$1"; }
mark_held() { printf "${LIMITS}begin isolation level read committed;\nset local role service_role;\nselect status||'/'||provider_refund_id from public.mark_marketplace_refund_processing('%s', '%s');\n" "$1" "$2"; gate_wait "$3"; }
hook_held() { printf "${LIMITS}begin isolation level read committed;\nset local role service_role;\nselect status||'/'||action from public.reconcile_marketplace_refund_webhook_event('%s', '%s', '%s', 15000);\n" "$1" "$2" "$3"; gate_wait "$4"; }
mark_now()  { printf "${LIMITS}set role service_role;\nselect status||'/'||provider_refund_id from public.mark_marketplace_refund_processing('%s', '%s');\n" "$1" "$2"; }
hook_now()  { printf "${LIMITS}set role service_role;\nselect status||'/'||action from public.reconcile_marketplace_refund_webhook_event('%s', '%s', '%s', 15000);\n" "$1" "$2" "$3"; }

# estado da reserva inteira: pedidos e lançamentos
refunds_res() { Q "select coalesce(string_agg(status||'/'||coalesce(provider_refund_id,'-'), ',' order by created_at, id), '-') from public.marketplace_refunds where reservation_id='$(id 001 $1)'"; }
ledger_res()  { Q "select coalesce(string_agg(entry_type||':'||bucket||':'||amount_cents||':'||reference_type, ',' order by entry_type, bucket, amount_cents), '-') from public.marketplace_ledger_entries where reservation_id='$(id 001 $1)'"; }
row_hash()    { Q "select md5(t::text) from public.marketplace_refunds t where t.id='$(id 003 $1)'"; }
is_hash() { case "$1" in [0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]*) [ ${#1} -eq 32 ] && echo yes || echo "no($1)" ;; *) echo "no($1)" ;; esac; }
L_RES="customer_refund_reserved:blocked:-13000:refund,customer_refund_reserved:refund_pending:13000:refund"
L_OPB="operator_blocked:blocked:13000:payment"
L_BASE="$L_RES,$L_OPB"
L_DONE="customer_refund_completed:refund_pending:-13000:refund,$L_BASE"
L_FAIL="customer_refund_failed:blocked:13000:refund,customer_refund_failed:refund_pending:-13000:refund,$L_BASE"

# ---- cenário de duas sessões -----------------------------------------------------
# race nome sufixo sql1 sql2 esperado(blocked|free) ; exporta S1XACT
race() {
  local sc=$2 n1="${RUN}_$2_s1" n2="${RUN}_$2_s2" p1 p2 got lock xid P1 P2
  GATES="$GATES $sc"; S1XACT=""
  echo "# $1"
  run_bg "$n1" "$3"; P1=$!
  if ! poll "select 1 from pg_stat_activity where application_name='$n1' and state='active' and query like '%race_lab.gate%'" 150; then
    check "$sc: sessão 1 parada no portão com a transação aberta" no yes
    open_gate "$sc"; wait_proc "$P1" "$n1" 600 || check "$sc: sessão 1 terminou dentro do limite" no yes
    check "$sc: sessão 1 terminou sem erro (rc)" "$(rc_of "$n1")" 0
    return
  fi
  p1=$(pid_of "$n1"); check "$sc: uma única sessão 1 desta execução" "$(echo "$p1" | tr ',' '\n' | grep -c .)" 1
  xid=$(Q "select backend_xid from pg_stat_activity where pid = $p1")
  S1XACT=$(Q "select xact_start from pg_stat_activity where pid = $p1")
  run_bg "$n2" "$4"; P2=$!
  if [ "$5" = blocked ]; then
    poll "select 1 from pg_stat_activity w where w.application_name='$n2' and w.wait_event_type='Lock' and $p1 = any(pg_blocking_pids(w.pid))" 150 && got=yes || got=no
    check "$sc: sessão 2 esperou por trava segurada pela sessão 1 (pid $p1)" "$got" yes
    p2=$(pid_of "$n2"); check "$sc: uma única sessão 2 desta execução" "$(echo "$p2" | tr ',' '\n' | grep -c .)" 1
    lock=$(Q "select coalesce(string_agg(l.locktype||':'||coalesce(l.transactionid::text, l.relation::regclass::text, l.objid::text, '?')||':'||l.mode, ','), '-') from pg_locks l where l.pid = '${p2:-0}' and not l.granted")
    echo "  trava observada: sessão 2 (pid $p2) aguarda [$lock]; xid da sessão 1 = $xid"
    check "$sc: trava aguardada é o transactionid da sessão 1" "$lock" "transactionid:$xid:ShareLock"
  else
    poll "select 1 from pg_stat_activity where application_name='$n2'" 100 && got=yes || got=no
    p2=$(pid_of "$n2")
    if [ "$got" = no ] && [ -s "$WORK/$n2.rc" ]; then got=yes; fi # conectou e já terminou entre as sondagens
    check "$sc: controle -- sessão 2 conectou" "$got" yes
    wait_proc "$P2" "$n2" 100 && got=yes || got=no
    check "$sc: controle -- sessão 2 terminou sem esperar a sessão 1" "$got" yes
    check "$sc: controle -- sessão 1 ainda no portão quando a sessão 2 terminou" "$(Q "select count(*) from pg_stat_activity where pid = $p1 and state='active' and query like '%race_lab.gate%'")" 1
    check "$sc: controle -- sessão 2 saiu com rc 0 antes de abrir o portão" "$(rc_of "$n2")" 0
  fi
  open_gate "$sc" || check "$sc: portão aberto" no yes
  wait_proc "$P1" "$n1" 600 || check "$sc: sessão 1 terminou dentro do limite" no yes
  wait_proc "$P2" "$n2" 600 || check "$sc: sessão 2 terminou dentro do limite" no yes
  check "$sc: sessão 1 terminou sem erro (rc)" "$(rc_of "$n1")" 0
  [ "$5" = blocked ] && check "$sc: sessão 2 terminou sem erro (rc)" "$(rc_of "$n2")" 0
}
single() { # appname sql -> saída; rc em $WORK; limitado a PROC_T
  printf '%s' "$2" | PT=$PROC_T PSQL_BASE "$1" > "$WORK/$1.out" 2>&1; echo $? > "$WORK/$1.rc"; }

# R0 -- controle de sobreposição: reservas diferentes
race "R0: controle -- 0094 em a0 segura x webhook em a5 (reservas diferentes)" a0 "$(mark_held "$(id 003 a0)" ref_a0 a0)" "$(hook_now "$(id 002 a5)" ref_a5 PAYMENT_REFUND_IN_PROGRESS)" free
check "R0: webhook em a5 processou" "$(out "${RUN}_a0_s2")" "processing/processing"

# C1 -- controle da captura de código de saída
echo "# C1: controle -- chamada inválida sai com rc != 0"
single "${RUN}_c1" "$(printf "set role service_role;\nselect * from public.reconcile_marketplace_refund_webhook_event('%s', 'ref_c1', 'PAYMENT_RECEIVED', 15000);\n" "$(id 002 a5)")"
RC=$(rc_of "${RUN}_c1"); check "C1: código de saída != 0 capturado" "$([ "$RC" != 0 ] && [ "$RC" != sem-rc ] && echo yes || echo "no($RC)")" yes
check "C1: erro esperado" "$(grep -o 'INVALID_REFUND_EVENT_TYPE' "$WORK/${RUN}_c1.out" | head -1)" INVALID_REFUND_EVENT_TYPE

# R1-R3 -- 0094 grava o id sem confirmar x webhook do mesmo id
for spec in "a1 PAYMENT_REFUNDED completed/completed completed $L_DONE" \
            "a2 PAYMENT_REFUND_IN_PROGRESS processing/processing processing $L_BASE" \
            "a3 PAYMENT_REFUND_DENIED failed/failed failed $L_FAIL"; do
  set -- $spec; s=$1; ev=$2; want_ret=$3; want_st=$4; want_led=$5
  race "R${s#a}: 0094 grava ref_$s sem commit x webhook $ev" "$s" "$(mark_held "$(id 003 $s)" "ref_$s" "$s")" "$(hook_now "$(id 002 $s)" "ref_$s" "$ev")" blocked
  check "R${s#a}: 0094 gravou o id" "$(out "${RUN}_${s}_s1")" "processing/ref_$s"
  check "R${s#a}: webhook correlaciona pelo id" "$(out "${RUN}_${s}_s2")" "$want_ret"
  check "R${s#a}: pedidos da reserva (um só, sem manual_review)" "$(refunds_res "$s")" "$want_st/ref_$s"
  check "R${s#a}: lançamentos da reserva inteira" "$(ledger_res "$s")" "$want_led"
done

# R4 -- ordem inversa, com estado antes/depois de cada passo
H0=$(row_hash a4); L0=$(ledger_res a4)
check "R4: estado inicial lido (hash)" "$(is_hash "$H0")" yes
check "R4: estado inicial da reserva" "$(refunds_res a4)|$L0" "pending/-|$L_BASE"
race "R4: webhook REFUNDED conclui sem commit x 0094 com o mesmo id" a4 "$(hook_held "$(id 002 a4)" ref_a4 PAYMENT_REFUNDED a4)" "$(mark_now "$(id 003 a4)" ref_a4)" blocked
H1=$(row_hash a4)
check "R4: estado após a corrida lido (hash)" "$(is_hash "$H1")" yes
check "R4: pedido mudou na corrida (antes != depois)" "$([ "$H0" != "$H1" ] && echo yes || echo no)" yes
check "R4: webhook vincula e conclui" "$(out "${RUN}_a4_s1")" "completed/completed"
check "R4: 0094 concorrente devolve o estado real" "$(out "${RUN}_a4_s2")" "completed/ref_a4"
check "R4: 0094 concorrente não gravou (updated_at = início da transação do webhook)" "$(Q "select (updated_at = '$S1XACT'::timestamptz)::int from public.marketplace_refunds where id='$(id 003 a4)'")" 1
check "R4: pedidos da reserva após a corrida" "$(refunds_res a4)" "completed/ref_a4"
check "R4: lançamentos da reserva após a corrida (reserva + uma conclusão)" "$(ledger_res a4)" "$L_DONE"

echo "# R4: reenvio do webhook"
single "${RUN}_a4_replay_hook" "$(hook_now "$(id 002 a4)" ref_a4 PAYMENT_REFUNDED)"
check "R4: reenvio do webhook rc 0" "$(rc_of "${RUN}_a4_replay_hook")" 0
check "R4: reenvio do webhook é no_op" "$(out "${RUN}_a4_replay_hook")" "completed/no_op"
H2=$(row_hash a4)
check "R4: pedido idêntico antes/depois do reenvio do webhook" "$(is_hash "$H2")|$H2" "yes|$H1"
check "R4: pedidos da reserva após o reenvio do webhook" "$(refunds_res a4)" "completed/ref_a4"
check "R4: lançamentos da reserva após o reenvio do webhook" "$(ledger_res a4)" "$L_DONE"

echo "# R4: nova chamada da 0094"
single "${RUN}_a4_replay_mark" "$(mark_now "$(id 003 a4)" ref_a4)"
check "R4: nova chamada da 0094 rc 0" "$(rc_of "${RUN}_a4_replay_mark")" 0
check "R4: nova chamada da 0094 devolve o estado real" "$(out "${RUN}_a4_replay_mark")" "completed/ref_a4"
H3=$(row_hash a4)
check "R4: pedido idêntico antes/depois da nova chamada da 0094" "$(is_hash "$H3")|$H3" "yes|$H2"
check "R4: pedidos da reserva após a nova chamada da 0094" "$(refunds_res a4)" "completed/ref_a4"
check "R4: lançamentos da reserva após a nova chamada da 0094" "$(ledger_res a4)" "$L_DONE"

echo "# $PASS ok, $FAILN falhas"
[ "$FAILN" -eq 0 ]
