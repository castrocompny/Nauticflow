#!/usr/bin/env bash
# 0097 (2ª parte): liberação de saldo (release_marketplace_reservation_balance)
# concorrendo com exclusão de saída, finalização de saída, alteração da
# reserva e outra liberação -- duas sessões psql reais, operações reais. SÓ no
# laboratório Supabase LOCAL e DESCARTÁVEL deste projeto, com dados fictícios.
#
# Mesmo destino fixado, guardas, portão e limpeza de
# race-0094-0093-refund-id.sh (leia o cabeçalho de lá): a sessão 1 executa a
# operação e fica parada num portão (race_lab.gate) com a transação aberta; a
# sessão 2 é iniciada e o portão só abre depois de comprovar, pelos pids desta
# execução, que a sessão 2 está esperando uma trava da sessão 1 ("espera") ou
# que ela terminou enquanto a sessão 1 continuava no portão ("sem espera").
#
#   X1: liberação segura (trava a reserva) x exclusão da saída encerrada
#       -> sem espera; exclusão recusada (DEPARTURE_FINALIZED)
#   X2: exclusão de saída agendada segura (cascata travou a reserva) x
#       liberação da reserva -> espera; liberação recusa (BOOKING_NOT_FOUND)
#   X3: finalização da saída segura x liberação -> sem espera; liberação
#       recusa (DEPARTURE_NOT_CONCLUDED); depois do commit, libera
#   X4: liberação segura x cancelamento da reserva -> espera; o cancelamento
#       só grava depois do commit da liberação
#   X5: cancelamento da reserva seguro x liberação -> espera; liberação recusa
#       (BOOKING_NOT_CONFIRMED) e não move saldo
#   X6: liberação segura x mesma liberação -> espera (trava por reserva);
#       a segunda devolve replay, sem par duplicado
#   X7a/X7b: liberação x exclusão da EMPRESA inteira, nas duas ordens
#   X7c/X7d: exclusão da empresa x liberação parada antes de gravar o
#       lançamento (janela alargada por instrumentação de laboratório: sessão
#       0 segura, sem commit, a mesma chave única e depois desfaz) -- a
#       exclusão espera a liberação, sem deadlock; X7d desfaz a exclusão e
#       confere par exato, saldos e reenvio
#   X8: reserva muda de empresa enquanto a liberação espera a empresa
#       original -> BOOKING_NOT_FOUND, sem movimentar saldo
# Ao fim: nenhum deadlock (pg_stat_database.deadlocks inalterado e nenhuma
# mensagem de deadlock nas sessões) e lançamentos conferidos por reserva.
#
# Uso (Bash, na raiz do repositório DO LABORATÓRIO, num laboratório novo):
#   NF_RACE_LAB_DISPOSABLE=1 bash supabase/tests/offline/race-0097-release-lock.sh --preflight &&
#   NF_RACE_LAB_DISPOSABLE=1 bash supabase/tests/offline/race-0097-release-lock.sh
# Saída: rc 0 só com todas as verificações ok; rc 1 com falha; rc 2 recusa.
# Os dados fictícios e o schema race_lab PERMANECEM no laboratório; descarte-o.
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
[ "$(Q "select count(*) from supabase_migrations.schema_migrations where version in ('0096','0097')")" = 2 ] || refuse "0096 e 0097 não estão aplicadas neste banco"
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

C=97970000-0000-4000-8000-00000000000a
R() { echo "97970000-0000-4000-8000-0000000001$1"; } # reservas (sufixo 2 hex)
DFIN=97970000-0000-4000-8000-0000000000d1   # encerrada, reservas e1..e6 pagas e bloqueadas
DOPEN=97970000-0000-4000-8000-0000000000d2  # em_andamento, reserva o1 paga e bloqueada
DSCHED=97970000-0000-4000-8000-0000000000d3 # agendada, reserva g1 paga, sem lançamento
DL0=$(Q "select deadlocks from pg_stat_database where datname = current_database()")

Q "create schema race_lab; create table race_lab.gate (k text primary key);
insert into public.companies (id, name) values ('$C', 'Corrida 0097');
insert into public.vessels (id, company_id, name, type, official_capacity) values ('97970000-0000-4000-8000-0000000000fa', '$C', 'Escuna R', 'escuna', 50);
insert into public.tours (id, company_id, name, slug, active) values ('97970000-0000-4000-8000-0000000000ea', '$C', 'Passeio R', 'corrida-0097', true);
insert into public.clients (id, company_id, name) values ('97970000-0000-4000-8000-0000000000ca', '$C', 'Cliente R');
insert into public.departures (id, company_id, tour_id, vessel_id, departs_at, capacity, status) values
  ('$DFIN',   '$C', '97970000-0000-4000-8000-0000000000ea', '97970000-0000-4000-8000-0000000000fa', now() + interval '10 days', 40, 'encerrada'),
  ('$DOPEN',  '$C', '97970000-0000-4000-8000-0000000000ea', '97970000-0000-4000-8000-0000000000fa', now() + interval '11 days', 40, 'em_andamento'),
  ('$DSCHED', '$C', '97970000-0000-4000-8000-0000000000ea', '97970000-0000-4000-8000-0000000000fa', now() + interval '12 days', 40, 'agendada');
insert into public.reservations (id, company_id, departure_id, client_id, people_count, total_cents, status, source)
select ('97970000-0000-4000-8000-0000000001' || s)::uuid, '$C', d::uuid, '97970000-0000-4000-8000-0000000000ca', 1, 15000, 'confirmada', 'manual'
  from (values ('e1','$DFIN'),('e2','$DFIN'),('e3','$DFIN'),('e4','$DFIN'),('e5','$DFIN'),('e6','$DFIN'),('a1','$DOPEN'),('c1','$DSCHED')) v(s, d);
insert into public.payments (id, company_id, reservation_id, status, amount_cents, operator_amount_cents, service_at_snapshot)
select ('97970000-0000-4000-8000-0000000002' || substr(r.id::text, 35, 2))::uuid, '$C', r.id, 'paid', 15000, 13000, now() - interval '3 days'
  from public.reservations r where r.company_id = '$C';
insert into public.marketplace_ledger_entries (company_id, entry_type, bucket, amount_cents, reference_type, reference_id, reservation_id)
select p.company_id, 'operator_blocked', 'blocked', 13000, 'payment', p.id, p.reservation_id
  from public.payments p where p.company_id = '$C' and p.reservation_id <> '$(R c1)';" >/dev/null || exit 2

LIMITS="set lock_timeout = '20s';\nset statement_timeout = '45s';\n"
gate_wait() {
  printf "reset role;\ndo \$\$ declare t0 timestamptz := clock_timestamp(); begin\n  while not exists (select 1 from race_lab.gate g where g.k = '%s') loop\n    if clock_timestamp() - t0 > interval '30 seconds' then raise exception 'RACE_GATE_TIMEOUT'; end if;\n    perform pg_sleep(0.05);\n  end loop;\nend \$\$;\ncommit;\n" "$1"; }
held() { printf "${LIMITS}begin isolation level read committed;\n%s\n" "$1"; gate_wait "$2"; } # sql sufixo-do-portão
now_sql() { printf "${LIMITS}%s\n" "$1"; }
rel() { printf "set local role service_role;\nselect released_cents||'/'||is_replay from public.release_marketplace_reservation_balance('%s');" "$1"; }
rel_now() { printf "set role service_role;\nselect released_cents||'/'||is_replay from public.release_marketplace_reservation_balance('%s');" "$1"; }
ledger_res() { Q "select coalesce(string_agg(entry_type||':'||bucket||':'||amount_cents, ',' order by entry_type, bucket, amount_cents), '-') from public.marketplace_ledger_entries where reservation_id='$(R $1)'"; }
L_BLK="operator_blocked:blocked:13000"
L_REL="operator_blocked:blocked:13000,operator_released:available:13000,operator_released:blocked:-13000"

# race nome sufixo sql1 sql2 esperado(wait|free) rc2-esperado ; imprime a trava observada
race() {
  local sc=$2 n1="${RUN}_$2_s1" n2="${RUN}_$2_s2" p1 p2 got lock xid P1 P2 t0
  GATES="$GATES $sc"
  echo "# $1"
  run_bg "$n1" "$3"; P1=$!
  if ! poll "select 1 from pg_stat_activity where application_name='$n1' and state='active' and query like '%race_lab.gate%'" 150; then
    check "$sc: sessão 1 parada no portão com a transação aberta" no yes
    open_gate "$sc"; wait_proc "$P1" "$n1" 600; check "$sc: sessão 1 rc" "$(rc_of "$n1")" 0; echo "  sessão 1: $(cat "$WORK/$n1.out")"; return
  fi
  p1=$(pid_of "$n1"); xid=$(Q "select backend_xid from pg_stat_activity where pid = $p1")
  run_bg "$n2" "$4"; P2=$!
  if [ "$5" = wait ]; then
    poll "select 1 from pg_stat_activity w where w.application_name='$n2' and w.wait_event_type='Lock' and $p1 = any(pg_blocking_pids(w.pid))" 150 && got=yes || got=no
    check "$sc: sessão 2 ESPEROU trava da sessão 1 (pid $p1)" "$got" yes
    p2=$(pid_of "$n2")
    lock=$(Q "select coalesce(string_agg(l.locktype||':'||l.mode, ','), '-') from pg_locks l where l.pid = '${p2:-0}' and not l.granted")
    echo "  trava aguardada pela sessão 2: [$lock] (xid da sessão 1 = $xid)"
  else
    wait_proc "$P2" "$n2" 100 && got=yes || got=no
    check "$sc: sessão 2 terminou SEM ESPERAR a sessão 1" "$got" yes
    check "$sc: sessão 1 ainda no portão quando a sessão 2 terminou" "$(Q "select count(*) from pg_stat_activity where pid = $p1 and state='active' and query like '%race_lab.gate%'")" 1
  fi
  open_gate "$sc"
  wait_proc "$P1" "$n1" 600 || check "$sc: sessão 1 terminou dentro do limite" no yes
  wait_proc "$P2" "$n2" 600 || check "$sc: sessão 2 terminou dentro do limite" no yes
  check "$sc: sessão 1 rc" "$(rc_of "$n1")" 0
  check "$sc: sessão 2 rc" "$(rc_of "$n2")" "$6"
  echo "  sessão 1: $(tr '\n' ' ' < "$WORK/$n1.out")"
  echo "  sessão 2: $(tr '\n' ' ' < "$WORK/$n2.out")"
}
single() { # appname sql -> saída; rc em $WORK; limitado a PROC_T
  printf '%s' "$2" | PT=$PROC_T PSQL_BASE "$1" > "$WORK/$1.out" 2>&1; echo $? > "$WORK/$1.rc"; }
has() { grep -q "$2" "$WORK/${RUN}_$1.out" && echo yes || echo "no($(tr '\n' ' ' < "$WORK/${RUN}_$1.out"))"; }

race "X1: liberação de e1 segura x exclusão da saída encerrada" x1 \
  "$(held "$(rel "$(R e1)")" x1)" "$(now_sql "delete from public.departures where id = '$DFIN';")" free 3
check "X1: exclusão recusada com DEPARTURE_FINALIZED" "$(has x1_s2 DEPARTURE_FINALIZED)" yes
check "X1: saída encerrada continua existindo" "$(Q "select count(*) from public.departures where id = '$DFIN'")" 1
check "X1: e1 liberada uma vez" "$(ledger_res e1)" "$L_REL"

race "X2: exclusão da saída agendada segura (cascata em c1) x liberação de c1" x2 \
  "$(held "delete from public.departures where id = '$DSCHED';" x2)" "$(now_sql "$(rel_now "$(R c1)")")" wait 3
check "X2: liberação recusou com BOOKING_NOT_FOUND" "$(has x2_s2 BOOKING_NOT_FOUND)" yes
check "X2: nenhum lançamento para c1" "$(ledger_res c1)" "-"

race "X3: finalização da saída de a1 segura x liberação de a1" x3 \
  "$(held "update public.departures set status = 'encerrada' where id = '$DOPEN';" x3)" "$(now_sql "$(rel_now "$(R a1)")")" free 3
check "X3: liberação recusou com DEPARTURE_NOT_CONCLUDED" "$(has x3_s2 DEPARTURE_NOT_CONCLUDED)" yes
check "X3: nada liberado durante a finalização" "$(ledger_res a1)" "$L_BLK"
single "${RUN}_x3_after" "$(now_sql "$(rel_now "$(R a1)")")"
check "X3: depois do commit da finalização, libera" "$(head -1 "$WORK/${RUN}_x3_after.out")" "13000/false"
check "X3: a1 liberada uma vez" "$(ledger_res a1)" "$L_REL"

race "X4: liberação de e3 segura x cancelamento de e3" x4 \
  "$(held "$(rel "$(R e3)")" x4)" "$(now_sql "update public.reservations set status = 'cancelada' where id = '$(R e3)';")" wait 0
check "X4: e3 liberada uma vez" "$(ledger_res e3)" "$L_REL"

race "X5: cancelamento de e4 seguro x liberação de e4" x5 \
  "$(held "update public.reservations set status = 'cancelada' where id = '$(R e4)';" x5)" "$(now_sql "$(rel_now "$(R e4)")")" wait 3
check "X5: liberação recusou com BOOKING_NOT_CONFIRMED" "$(has x5_s2 BOOKING_NOT_CONFIRMED)" yes
check "X5: saldo de e4 não foi movido" "$(ledger_res e4)" "$L_BLK"

race "X6: liberação de e5 segura x mesma liberação" x6 \
  "$(held "$(rel "$(R e5)")" x6)" "$(now_sql "$(rel_now "$(R e5)")")" wait 0
check "X6: segunda liberação devolveu replay" "$(head -1 "$WORK/${RUN}_x6_s2.out")" "13000/true"
check "X6: e5 com um único par de liberação" "$(ledger_res e5)" "$L_REL"

echo "# conferência final"
check "e2 e e6 (não usadas) intactas" "$(ledger_res e2)|$(ledger_res e6)" "$L_BLK|$L_BLK"
check "nenhum par de liberação duplicado na empresa" "$(Q "select count(*) from (select reservation_id from public.marketplace_ledger_entries where company_id = '$C' and entry_type = 'operator_released' group by reservation_id having count(*) <> 2) x")" 0
check "saldo liberado total = 4 reservas x 13000" "$(Q "select coalesce(sum(amount_cents), 0) from public.marketplace_ledger_entries where company_id = '$C' and bucket = 'available'")" 52000
check "nenhum deadlock no banco" "$(Q "select deadlocks - $DL0 from pg_stat_database where datname = current_database()")" 0
check "nenhuma sessão relatou deadlock" "$(cat "$WORK"/*.out 2>/dev/null | grep -ci deadlock)" 0

# ---- X7: exclusão da EMPRESA inteira x liberação -------------------------------------
# Cascata da exclusão da empresa: trava a linha de companies e depois apaga
# saídas/reservas/pagamentos/lançamentos (FKs on delete cascade). A liberação
# trava a reserva (for share) e, ao inserir o lançamento, a FK
# marketplace_ledger_entries.company_id pede KEY SHARE na empresa. Ordens
# opostas: empresa -> reserva x reserva -> empresa.
co() { echo "$1-0000-4000-8000-00000000000a"; }
rs() { echo "$1-0000-4000-8000-000000000101"; }
fx() { # prefixo de 8 hex -> empresa com saída encerrada e uma reserva paga e bloqueada
  Q "insert into public.companies (id, name) values ('$1-0000-4000-8000-00000000000a', 'Corrida 0097 X7 $1');
insert into public.vessels (id, company_id, name, type, official_capacity) values ('$1-0000-4000-8000-0000000000fa', '$1-0000-4000-8000-00000000000a', 'Escuna', 'escuna', 50);
insert into public.tours (id, company_id, name, slug, active) values ('$1-0000-4000-8000-0000000000ea', '$1-0000-4000-8000-00000000000a', 'Passeio', 'corrida-0097-$1', true);
insert into public.clients (id, company_id, name) values ('$1-0000-4000-8000-0000000000ca', '$1-0000-4000-8000-00000000000a', 'Cliente');
insert into public.departures (id, company_id, tour_id, vessel_id, departs_at, capacity, status) values ('$1-0000-4000-8000-0000000000d1', '$1-0000-4000-8000-00000000000a', '$1-0000-4000-8000-0000000000ea', '$1-0000-4000-8000-0000000000fa', now() + interval '20 days', 40, 'encerrada');
insert into public.reservations (id, company_id, departure_id, client_id, people_count, total_cents, status, source) values ('$1-0000-4000-8000-000000000101', '$1-0000-4000-8000-00000000000a', '$1-0000-4000-8000-0000000000d1', '$1-0000-4000-8000-0000000000ca', 1, 15000, 'confirmada', 'manual');
insert into public.payments (id, company_id, reservation_id, status, amount_cents, operator_amount_cents, service_at_snapshot) values ('$1-0000-4000-8000-000000000201', '$1-0000-4000-8000-00000000000a', '$1-0000-4000-8000-000000000101', 'paid', 15000, 13000, now() - interval '3 days');
insert into public.marketplace_ledger_entries (company_id, entry_type, bucket, amount_cents, reference_type, reference_id, reservation_id) values ('$1-0000-4000-8000-00000000000a', 'operator_blocked', 'blocked', 13000, 'payment', '$1-0000-4000-8000-000000000201', '$1-0000-4000-8000-000000000101');" >/dev/null || { echo "setup X7 $1 falhou"; exit 2; }; }
state7() { # prefixo -> empresa existe | lançamentos da empresa | lançamentos ligados à reserva (qualquer empresa)
  Q "select (select count(*) from public.companies where id = '$(co $1)')||'|'||(select coalesce(string_agg(entry_type||':'||bucket||':'||amount_cents, ',' order by entry_type, bucket, amount_cents), '-') from public.marketplace_ledger_entries where company_id = '$(co $1)')||'|'||(select count(*) from public.marketplace_ledger_entries where reference_id = '$(rs $1)' or reservation_id = '$(rs $1)')"; }
fx 97975000; fx 97976000; fx 97977000
DL7=$(Q "select deadlocks from pg_stat_database where datname = current_database()")

race "X7a: liberação segura x exclusão da empresa" x7a \
  "$(held "$(rel "$(rs 97975000)")" x7a)" "$(now_sql "delete from public.companies where id = '$(co 97975000)';")" wait 0
check "X7a: empresa e todos os seus lançamentos removidos juntos" "$(state7 97975000)" "0|-|0"

race "X7b: exclusão da empresa segura x liberação" x7b \
  "$(held "delete from public.companies where id = '$(co 97976000)';" x7b)" "$(now_sql "$(rel_now "$(rs 97976000)")")" wait 3
check "X7b: liberação recusou com BOOKING_NOT_FOUND" "$(has x7b_s2 BOOKING_NOT_FOUND)" yes
check "X7b: empresa e todos os seus lançamentos removidos juntos" "$(state7 97976000)" "0|-|0"

# X7c/X7d: a janela apontada pela revisão -- a liberação está no meio (parada
# antes de gravar o lançamento) quando a exclusão da empresa começa.
# Instrumentação SÓ de laboratório para alargar essa janela (de
# microssegundos): a sessão 0 insere, sem commit, uma linha com a MESMA chave
# única que a liberação vai inserir (empresa $C de outra fixture,
# reservation_id nulo) e depois faz ROLLBACK -- a liberação fica esperando no
# índice único. Exigido: a exclusão ESPERA a liberação, as duas terminam sem
# erro e não há deadlock.
#   X7c: a exclusão da empresa é confirmada -> empresa sai com tudo.
#   X7d: a exclusão da empresa é desfeita -> confere o par exato de
#        lançamentos, os saldos por bucket e o reenvio sem duplicação.
LBAL() { Q "select coalesce(string_agg(bucket||'='||s, ',' order by bucket), '-') from (select bucket, sum(amount_cents) s from public.marketplace_ledger_entries where company_id = '$(co $1)' group by bucket) x"; }
CBAL0=$(Q "select coalesce(sum(amount_cents), 0)||'/'||count(*) from public.marketplace_ledger_entries where company_id = '$C'")
x7_window() { # nome sufixo prefixo sql-da-exclusão
  local sc=$2 n0="${RUN}_$2_s0" n1="${RUN}_$2_s1" n2="${RUN}_$2_s2" p0 p1 p2 got t1 t2 P0 P1 P2
  echo "# $1"; GATES="$GATES $sc"
  run_bg "$n0" "$(printf "${LIMITS}begin;\ninsert into public.marketplace_ledger_entries (company_id, entry_type, bucket, amount_cents, reference_type, reference_id, reservation_id) values ('$C', 'operator_released', 'blocked', -1, 'release', '$(rs $3)', null);\ndo \$\$ declare t0 timestamptz := clock_timestamp(); begin\n  while not exists (select 1 from race_lab.gate g where g.k = '%s') loop\n    if clock_timestamp() - t0 > interval '30 seconds' then raise exception 'RACE_GATE_TIMEOUT'; end if;\n    perform pg_sleep(0.05);\n  end loop;\nend \$\$;\nrollback;\n" "$sc")"; P0=$!
  poll "select 1 from pg_stat_activity where application_name='$n0' and state='active' and query like '%race_lab.gate%'" 150 && got=yes || got=no
  check "$sc: sessão 0 segurando a chave única" "$got" yes
  p0=$(pid_of "$n0")
  run_bg "$n1" "$(now_sql "$(rel_now "$(rs $3)")")"; P1=$!
  poll "select 1 from pg_stat_activity w where w.application_name='$n1' and w.wait_event_type='Lock' and $p0 = any(pg_blocking_pids(w.pid))" 150 && got=yes || got=no
  check "$sc: liberação parada no índice único, esperando a sessão 0" "$got" yes
  p1=$(pid_of "$n1")
  run_bg "$n2" "$(now_sql "$4")"; P2=$!
  poll "select 1 from pg_stat_activity w where w.application_name='$n2' and w.wait_event_type='Lock' and '${p1:-0}' = any(pg_blocking_pids(w.pid))" 150 && got=yes || got=no
  check "$sc: SOBREPOSIÇÃO -- exclusão da empresa esperando a liberação" "$got" yes
  p2=$(pid_of "$n2")
  echo "  travas aguardadas: liberação [$(Q "select coalesce(string_agg(locktype||':'||mode, ','), '-') from pg_locks where pid = '${p1:-0}' and not granted")] bloqueada por $(Q "select pg_blocking_pids(${p1:-0})::text") (sessão 0 = $p0); exclusão [$(Q "select coalesce(string_agg(locktype||':'||mode, ','), '-') from pg_locks where pid = '${p2:-0}' and not granted")] bloqueada por $(Q "select pg_blocking_pids(${p2:-0})::text") (liberação = $p1)"
  open_gate "$sc"
  wait_proc "$P0" "$n0" 600 || check "$sc: sessão 0 terminou" no yes
  wait_proc "$P1" "$n1" 600 && t1=yes || t1=no
  wait_proc "$P2" "$n2" 600 && t2=yes || t2=no
  check "$sc: liberação terminou dentro do limite" "$t1" yes
  check "$sc: exclusão terminou dentro do limite" "$t2" yes
  echo "  liberação (rc $(rc_of "$n1")): $(tr '\n' ' ' < "$WORK/$n1.out")"
  echo "  exclusão  (rc $(rc_of "$n2")): $(tr '\n' ' ' < "$WORK/$n2.out")"
  check "$sc: liberação concluída (rc 0, 13000/false)" "$(rc_of "$n1")|$(head -1 "$WORK/$n1.out")" "0|13000/false"
  check "$sc: exclusão terminou sem erro (rc 0)" "$(rc_of "$n2")" 0
  check "$sc: sessões sem deadlock" "$(cat "$WORK/$n0.out" "$WORK/$n1.out" "$WORK/$n2.out" 2>/dev/null | grep -ci deadlock)" 0
}
x7_window "X7c: liberação no meio x exclusão da empresa (confirmada)" x7c 97977000 \
  "delete from public.companies where id = '$(co 97977000)';"
check "X7c: empresa removida com todos os lançamentos, nada da reserva sobrou" "$(state7 97977000)" "0|-|0"

fx 97978000
x7_window "X7d: liberação no meio x exclusão da empresa (desfeita)" x7d 97978000 \
  "begin;
delete from public.companies where id = '$(co 97978000)';
rollback;"
check "X7d: empresa preservada, par exato de lançamentos" "$(state7 97978000)" "1|$L_REL|3"
check "X7d: saldos por bucket (available 13000, blocked 0)" "$(LBAL 97978000)" "available=13000,blocked=0"
single "${RUN}_x7d_resend" "$(now_sql "$(rel_now "$(rs 97978000)")")"
check "X7d: reenvio devolve replay" "$(rc_of "${RUN}_x7d_resend")|$(head -1 "$WORK/${RUN}_x7d_resend.out")" "0|13000/true"
check "X7d: reenvio não duplicou lançamentos" "$(state7 97978000)|$(LBAL 97978000)" "1|$L_REL|3|available=13000,blocked=0"
check "X7c/X7d: lançamentos da empresa da sessão 0 inalterados (rollback)" "$(Q "select coalesce(sum(amount_cents), 0)||'/'||count(*) from public.marketplace_ledger_entries where company_id = '$C'")" "$CBAL0"

# X8: a reserva muda de empresa enquanto a liberação espera a trava da empresa
# original -> a liberação encerra sem movimentar saldo.
echo "# X8: reserva muda de empresa entre a leitura e a trava"
fx 97979000; fx 9797a000
GATES="$GATES x8"
n1="${RUN}_x8_s1"; n2="${RUN}_x8_s2"
run_bg "$n1" "$(held "select 1 from public.companies where id = '$(co 97979000)' for update;" x8)"; P1=$!
poll "select 1 from pg_stat_activity where application_name='$n1' and state='active' and query like '%race_lab.gate%'" 150 && got=yes || got=no
check "X8: sessão 1 segurando a empresa original (for update)" "$got" yes
p1=$(pid_of "$n1")
run_bg "$n2" "$(now_sql "$(rel_now "$(rs 97979000)")")"; P2=$!
poll "select 1 from pg_stat_activity w where w.application_name='$n2' and w.wait_event_type='Lock' and $p1 = any(pg_blocking_pids(w.pid))" 150 && got=yes || got=no
check "X8: liberação ESPEROU a trava da empresa original" "$got" yes
single "${RUN}_x8_move" "$(now_sql "update public.reservations set company_id = '$(co 9797a000)', departure_id = '9797a000-0000-4000-8000-0000000000d1', client_id = '9797a000-0000-4000-8000-0000000000ca' where id = '$(rs 97979000)';")"
check "X8: reserva movida para outra empresa enquanto a liberação esperava" "$(rc_of "${RUN}_x8_move")" 0
open_gate x8
wait_proc "$P1" "$n1" 600 || check "X8: sessão 1 terminou" no yes
wait_proc "$P2" "$n2" 600 || check "X8: liberação terminou" no yes
echo "  liberação (rc $(rc_of "$n2")): $(tr '\n' ' ' < "$WORK/$n2.out")"
check "X8: liberação encerrou com BOOKING_NOT_FOUND" "$(has x8_s2 BOOKING_NOT_FOUND)" yes
check "X8: nenhum lançamento de liberação para a reserva" "$(Q "select count(*) from public.marketplace_ledger_entries where reference_id = '$(rs 97979000)' and entry_type = 'operator_released'")" 0
check "X8: saldos das duas empresas inalterados" "$(LBAL 97979000)|$(LBAL 9797a000)" "blocked=13000|blocked=13000"
check "X7/X8: nenhum deadlock no banco" "$(Q "select deadlocks - $DL7 from pg_stat_database where datname = current_database()")" 0
check "X7/X8: nenhuma sessão relatou deadlock" "$(cat "$WORK"/*x7*.out "$WORK"/*x8*.out 2>/dev/null | grep -ci deadlock)" 0

echo "# $PASS ok, $FAILN falhas"
[ "$FAILN" -eq 0 ]
