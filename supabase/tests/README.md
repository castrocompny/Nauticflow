# Testes de banco (pgTAP) -- ensaio local isolado

Os testes de `database/` rodam só num Postgres local descartável. Nada aqui
valida produção, staging ou um projeto Supabase novo. A execução mais recente
das três suítes SQL e o build da main local estão no checkpoint abaixo; as
demais seções preservam rodadas históricas e receitas, com datas e limites
próprios. Nenhum teste foi reexecutado nesta edição documental de 2026-11-25.
Os cenários `d1,d2` de concorrência real da 0092 com `link_asaas_subscription`
(0030) continuam não executados; o PASS com cliente fake valida o harness,
não essas RPCs. O PASS real `e1,e2` da 0091 pertence à rodada anterior descrita
na seção de revalidação, não ao novo ensaio sequencial.

## Checkpoint de validação local da main — 2026-11-24/25

Fonte: `58fdcc8f120b8c9fc8210019b580610de7f7c3a4`, checkout
`D:/Projetos/_recovery/nauticflow-asaas-main-20261023`. As três alterações
documentais posteriores não modificam o executável ensaiado. Sem push,
deploy, SQL remoto, chamada ao Asaas ou operação financeira real.

### Aplicação e harness (2026-11-24)

- Vitest: **18 arquivos, 410 testes aprovados**, com a barreira de rede de
  `vitest.setup.ts`; aviso de configuração ESM/CommonJS, sem falha da suíte.
- TypeScript: `--noEmit --incremental false`, exit 0.
- ESLint completo: `--no-cache`, exit 0, zero erros/quatro avisos `<img>`.
- Harness simulado `all`: **233 verificações, zero falhas**. Evidências
  conferidas e copiadas para
  `C:/Users/Davi Lima/AppData/Local/hermes/cache/scratch/nf-release-harness-20261124T201401Z-515/`.
  Não é execução SQL ou prova de concorrência real.

### Instalação nova e pgTAP sequencial (2026-11-24)

- Laboratório aprovado: `nf-release-0090-0092-20261124-b-db`, volume novo
  `nf-release-0090-0092-20261124-b-pgdata`; PostgreSQL 17.6 em `network=none`,
  sem portas publicadas. Migradores reais Auth/Storage em imagens já em cache,
  compartilhando somente o namespace do banco; dados/credenciais fictícios.
- **85 arquivos de `supabase/migrations` selecionados e aplicados**, uma
  transação por arquivo, retorno zero, incluindo 0090, 0091 e 0092 inteiras.
  Seletor de nomes numéricos seguidos de `_`: `0000b_*`/`0000c_*` ficaram fora;
  0032/0033 e 0083–0088 não constam na cadeia examinada. Bootstrap da plataforma,
  revogação de defaults da receita e setup de teste são etapas separadas.
  Não é uma reprodução fiel da cadeia de Production.
- Suporte auxiliar: `setup/service_role_platform_grants.sql`, pgTAP em
  `extensions`, `USAGE` nesse schema para `authenticated`/`service_role` e
  `SELECT` em `admin_audit_log` para `service_role`. Esses grants permanecem
  somente no laboratório; não são alterações de produto nem autorização remota.

| Suíte exata da worktree | Asserções |
| --- | ---: |
| `marketplace_transfer_conflict_capture.test.sql` | **63/63** |
| `marketplace_refund_replay_isolation.test.sql` | **19/19** |
| `staging_trial_atomic_grant.test.sql` | **27/27** |

- Coleta aprovada: plano TAP único, sequência completa, sem `not ok`, bailout,
  TODO/SKIP ou stderr; hashes dos três testes conferidos. As transações de teste
  terminaram em rollback; contagens verificadas ao final: companies, refunds,
  ledger, conflicts, policy e audit, todas zero. Isso não remove os grants
  auxiliares persistidos no laboratório.
- Tentativa a preservada: bootstrap falhou antes das migrations de produto
  porque o preparador usou TCP onde o servidor temporário exige o socket
  `/var/run/postgresql`; container exit 2, sem confirmação de shutdown limpo.
  Não houve reset/reutilização desse volume. No banco b, a primeira coleta
  produziu 63 asserções aprovadas, mas o executor reprovou pelo NOTICE de pgTAP
  já existente; FAIL preservado. A nova coleta usou
  `SET client_min_messages=warning` só na sessão, com testes/produto intactos.
- Verificação dos corpos: o transporte `subprocess` em modo texto no Windows
  converteu LF em CRLF no stdin; os três hashes instalados correspondem às fontes
  com essa transformação demonstrada, não ao hash bruto LF. Não declarar
  igualdade byte a byte com a fonte LF nem atribuir essa diferença a edição SQL.
- Banco b encerrado por `pg_ctl stop -m fast -w`, com log de shutdown e exit 0,
  sem OOM; migradores também exit 0. Recursos antigos preservados por comparação
  dos metadados de identidade/estado/mounts/rede. Isso não comprova imutabilidade
  física integral dos volumes nem muda o histórico de encerramento do lab d.
- Evidências:
  `C:/Users/Davi Lima/AppData/Local/hermes/cache/scratch/nf-release-0090-0092-20261124/`:
  `run-b/migration-manifest.json`, `run-b/apply/`, `run-b/test-only-support.sql`,
  `verified-tests/results.json`, TAPs, `post-test-counts.txt`, `final-state.json`
  e `shutdown-log.txt`. Não houve reexecução de concorrência ou HTTP nessa rodada.

### Build isolado do mesmo commit (2026-11-25)

- **BUILD PASS LOCAL**, exit 0: Next 16.3.6/Turbopack, Node 22.23.2, npm 10.9.8;
  compilação, TypeScript e geração de páginas concluídos. **244 fontes**
  conferidas contra o arquivo do commit, sem `.env`/`.serena` ou build anterior.
- Dependências Linux do volume `nfnb-fec37981-work` montadas somente leitura
  no preparador e copiadas para volume novo; `package.json`/lockfile iguais.
  Sem pull, instalação ou download de pacotes. Sem credenciais reais.
- Executor em rede interna, sem rota padrão ou portas; DNS sink sem
  encaminhamento e proxy CONNECT com allowlist exclusiva de
  `fonts.googleapis.com:443`/`fonts.gstatic.com:443`, sem interceptação TLS.
  Gates positivos/negativos aprovados antes do build. As 17 conexões permitidas
  e cinco recusadas do proxy incluem sondas; não equivalem a downloads únicos.
- Rota `/api/webhooks/asaas` verificada nos manifestos e em
  `server/app/api/webhooks/asaas/route.js`; `BUILD_ID=BC-ztvBPv58VqxOn74MC-`.
  Houve 36 diagnósticos `DYNAMIC_SERVER_USAGE` por `cookies()`; rotas afetadas
  classificadas como dinâmicas e build exit 0. Não houve `next start`, teste HTTP
  ou demonstração do comportamento financeiro/runtime dessa versão.
- Fechamento inicial incompleto: o keepalive do gate como PID 1 não tratou
  SIGTERM. O resultado inicial foi preservado; após verificar o processo exato,
  instalou-se handler normal por inspector em loopback, desconectado antes do
  novo SIGTERM. Sem parada forçada. Na conferência final, os sete containers
  próprios estavam `exited`, todos exit 0 e sem OOM; recursos preexistentes
  preservados. Volume novo `nf-build-58fdcc8-20261125-a-work` mantido.
- Evidências:
  `C:/Users/Davi Lima/AppData/Local/hermes/cache/scratch/nf-build-58fdcc8-20261125/`:
  `completion.json` (fechamento verificado), `result.json` (fechamento inicial
  incompleto), `build.log`, `sources.json`, `artifacts.json` e `gates/`.
  Essas pastas de cache local não são backup permanente.

### Limites e gates ainda abertos

Estes resultados fecham os escopos locais nomeados, não a publicação. Continuam
abertos: revisão de integração/segurança e riscos P1/P2, concorrência real `d1,d2`,
operação/visibilidade/recuperação da 0090 e gravação autorizada da política
`100/3600`, tratamento explícito da 0092 de Staging na publicação, equivalência
com o alvo e sequência controlada banco/aplicação considerando gatilhos de push.
Não recriar migrations ausentes, alterar integrações/flags ou publicar por
inferência de um PASS. Edição documental não exige repetir estes testes.

## `setup/` não é migration de produto

`setup/service_role_platform_grants.sql` existe só para o ensaio local. Nunca
copie esse arquivo para `supabase/migrations/` do repositório e nunca o aplique
em ambiente remoto.

Ele existe porque nenhuma migration concede ao `service_role` privilégios em
`payments`, `marketplace_withdrawals`, `processed_webhook_events` e
`subscriptions`: esses privilégios vêm dos default privileges da plataforma
(a 0053 concede SELECT só no ledger). A imagem local recente dá ao
`service_role` apenas `Dxtm` (TRUNCATE/REFERENCES/TRIGGER/MAINTAIN) em tabelas
criadas por `postgres`. Passar com o bootstrap prova só que a chain funciona
quando esses privilégios existem; não prova que um ambiente qualquer os tenha.

## Lacunas da chain

As migrations 0083–0088 não constam neste checkout; a origem dessa lacuna não
foi determinada.
O ensaio histórico dessa receita aplicou 0001–0082 e 0089. A 0090 foi aplicada sozinha, depois, só no
laboratório offline `nf-bootstrap-offline-a01` (2026-10-29); desde então esse
banco não tem mais o schema das rodadas anteriores. Na rodada 2 os objetos da
0090 ali existentes foram atualizados por script local registrado (colunas
`*_class`, checks, chave de agrupamento e função), não pela reaplicação do
arquivo. `0000b_*`/`0000c_*` são puladas pelo CLI
(nome fora do padrão).

## 0090 em laboratório novo (`nf-0090-fresh-20261029-a01`, 2026-10-29)

Pré-requisitos aplicados do zero, em banco novo e isolado (sem rede, sem
portas): migrations do Auth e do Storage pelas próprias imagens, uma vez;
`revoke-api-privileges.sql` (ordem inferida); as 82 migrations do checkout;
`setup/service_role_platform_grants.sql`; a 0090 inteira (rc 0).

- Primeira rodada: FAIL, 59/60 na suíte da 0090. O teste 45 procurava `bad`,
  `chave@` e `aaaa…` no JSON da linha inteira, e um UUID aleatório terminado
  em `…a4bade` casou com `%bad%`. Falso positivo do teste, não da migration.
- Correção (só no teste): o predicado olha apenas `event_key`,
  `notification_id` e `provider_transfer_id`, comparando com os valores exatos
  que as fixtures enviam como inválidos/excessivos. Três controles novos
  (UUID com `bad`, identificadores aceitos com `bad`, um vazamento plantado em
  cada campo); plano 60 → 63.
- Rodada oficial seguinte: PASS 63/63 (0090), 18/18, 22/22, 40/40 e 17/17.
  Corpo da RPC (md5 `aae74be0daa44c7d31c03241e1c47fd6`), catálogo e contagens
  iguais antes e depois; a 0090 não mudou.
- O FAIL e o diagnóstico ficam preservados junto do PASS nas evidências do
  laboratório.
- Evidências da rodada aprovada:
  `D:/Projetos/_recovery/nf-0090-fresh-20261029-a01/round-t45-20261029T182603Z-afdc72eb/`.
- Encerramento registrado naquela execução: `pg_ctl stop -m fast -w` como
  `postgres` (`stop.txt`; o rc 137 do `docker exec` veio do container parar
  com o exec aberto); o log contém `received fast shutdown request` e
  `database system is shut down`; estado final do container `exited`, exit 0,
  sem OOM. Container `nf-0090-fresh-20261029-a01-db` e volume
  `nf-0090-fresh-20261029-a01-pgdata` preservados (nenhuma remoção;
  `final-resources.txt` lista os containers, o volume consta montado em
  `preflight.txt`).

Aquele laboratório prova só o banco local: não cobre HTTP/PostgREST, a rota, o
Asaas nem equivalência com o Supabase remoto (a rota com PostgREST real está na
seção seguinte).

## Prova local real da rota com PostgREST (`nf-0090-pgrst-…-990d319d`, 2026-10-30 UTC)

Resultado registrado: **PASS** (funcional e encerramento). Evidências:
`D:/Projetos/_recovery/nf-0090-pgrst-20261030T010017Z-990d319d/`
(`MANIFEST.sha256`, 389 arquivos, sha256
`73345af7b9d96f0471c85fb8a0e713c9269b4de85cd934aebdc3c7e524ba492e`; exclui
`creds/`). Executado LOCALMENTE, com dados e credenciais fictícios; nada
alcançou Asaas, produção, staging ou dinheiro.

O que roda de verdade: `POST()` da rota do commit `184f453` (route.ts sha256
`41ebef80…`) chamado diretamente com `Request` real → SDK
`@supabase/supabase-js` → HTTP → PostgREST 16.1 → PostgreSQL 17.6. Substituídos
só `security-log` (registro local) e `verifyAsaasPaymentSettled`/
`revalidatePath` (falham se chamados; nenhuma chamada). Um adaptador de `fetch`
aceita só a origem do PostgREST novo e remove `/rest/v1` (papel do Kong, **não
testado**). Não é E2E do Next.js: não prova HTTP de entrada, roteamento,
build nem deploy.

Preparação:
- 85 arquivos SQL com rc 0: `revoke-api-privileges.sql`, chain de 82
  migrations conferida contra o HEAD, `setup/service_role_platform_grants.sql`
  (grants de plataforma só de teste) e a 0090 aplicada uma única vez. Migradores
  de Auth e Storage uma vez cada. Corpo da RPC da 0090: md5
  `aae74be0daa44c7d31c03241e1c47fd6`.
- `pg_hba` só do banco novo: linha `local all authenticator scram-sha-256`
  (o container do Postgres não tem usuário `postgrest` para o mapa `peer`);
  original preservado no container. O PostgREST autentica por senha pelo socket.
- Ajuste registrado: o primeiro `docker create` do banco falhou com acesso
  negado ao arquivo de credencial do próprio laboratório (restrição de ACL);
  depois da correção da ACL desses arquivos o create passou (`logs/create.txt`).
  O detalhe dos comandos de ACL não está nos artefatos do laboratório.

Isolamento (`gate/GATE.txt`, antes de qualquer migration do produto):
PostgreSQL sem rede; PostgREST e executor em rede nova `internal`, sem portas
publicadas; sem `docker.sock` nem credenciais reais montadas. Controle positivo:
HTTP 200 do PostgREST novo dentro da rede interna. Controle negativo: TCP direto
(não a guarda de `fetch`) da rede interna para um alvo local exclusivo deu
`ENETUNREACH`, e o mesmo alvo respondeu 200 pela rede dele. Sem rota padrão na
rede interna. O DNS embutido do Docker não foi exercitado: não é prova
universal de isolamento.

Entregas (uma chamada `POST` cada, mesmo corpo `TRANSFER_FAILED` para saque
fictício `completed`):
- **A, sem política:** 0089 respondeu HTTP 400 `P0001`
  `TERMINAL_OUTCOME_CONFLICT`; captura `P0001` `CONFLICT_CAPTURE_POLICY_MISSING`;
  rota 422/corpo preservados, log de recusa, nada capturado.
- **B, política de laboratório** (capacidade 5, janela de 365 dias): resposta
  financeira antes do envio da captura; `recorded`, UUID, contagem 1,
  argumentos exatos; fotografia `single`/`both`/`completed` visível em sessão
  observadora independente; janela com 1 vaga.
- **C, repetição:** `repeated`, mesmo UUID, contagem 2; só `occurrence_count`
  e `last_observed_at` mudaram; fotografia inicial e vaga preservadas.
- Nas três: saque, ledger e marcas iguais ao baseline; marca da tentativa
  FAILED ausente; nenhum destino fora da allowlist.

Exercitou só `TERMINAL_OUTCOME_CONFLICT` e a recusa por política ausente; não
generalizar para os outros códigos. Fora desta prova: timeout/queda reais (o
abort do cliente não prova cancelamento no banco), pré-checagem real,
capacidade esgotada, Kong, Next.js. Política e credenciais do laboratório não
são configuração de produção.

Encerramento registrado: PostgREST e alvo negativo por SIGTERM (exit 0, sem
OOM); PostgreSQL por `pg_ctl stop -m fast -w` como `postgres`, log com
`database system is shut down`, container exit 0, sem OOM (o rc 137 do
`docker exec` é separado do exit do container). Artefatos finais: 12
containers encerrados, 2 volumes e 2 redes preservados; recursos preexistentes
inalterados.

## Build Next.js local do commit `0426a46` (`nf-next-build-net-…-fec37981`, 2026-11-01 UTC)

As provas acima (Vitest com mocks e a rota com PostgREST) **não executaram o
build**; isso continua verdadeiro para elas. O build foi executado depois,
nesta rodada separada. Resultado registrado: **BUILD PASS LOCAL**. Evidências:
`D:/Projetos/_recovery/nf-next-build-net-20261101T193119Z-fec37981/`
(`SHA256SUMS`, 70 arquivos, sha256
`2abfde554b4ed3949c4487005593435d430c44bb7cbe7bcf6517962a0768d296`). A rodada
anterior, bloqueada por Engine parado, está em
`nf-next-build-net-20261101T192537Z-66709870/`.

Fonte e dependências:
- Commit `0426a46fb288eeb1946e7f23551c7dc0c70efbe6`. 226 arquivos selecionados
  (`src`, `public`, configs do Next/Tailwind/PostCSS/TS/Sentry e
  `vitest.config.ts`; sem `.env*`, `.serena`, `supabase/`, `.next` ou
  tsbuildinfo), 226/226 iguais aos blobs do commit. `package.json` `94e712c2…`
  e `package-lock.json` `c4533bc64eba890d784d5a3861d0d7874faba59098540ac43164797dddb07717`
  (blob LF), inalterado após a instalação.
- Ajuste registrado: o primeiro `git archive` saiu com CRLF por
  `core.autocrlf=true` do gitconfig do sistema; foi rejeitado (preservado como
  `REJECTED-crlf-…`) e refeito com `-c core.autocrlf=false` (tar
  `1d8000cdf7817feb616bab3e5c3e262be06c441de0993b237a254773a4306ab7`, LF)
  antes do build.
- Imagem em cache `postgres-meta:v0.97.0`, ID
  `sha256:e7da2ab376a7ff7b1e0c8dc98176dddab1f3646dded244d74e26c4e50a1d58c2`,
  `--pull never`. Runtime medido: Node 22.23.2, npm 10.9.8, Linux x64, glibc 2.36.
- `npm ci --ignore-scripts --no-audit --no-fund`: rc 0, 573 pacotes, lockfile
  preservado, bindings GNU confirmados (`@next/swc-linux-x64-gnu` 16.3.6,
  sharp, lightningcss, rolldown).

Build (`npm run build`): Next 16.3.6/Turbopack, rc 0, sem OOM; compilação e
verificação TypeScript concluídas; `.next` ausente antes da execução e
artefatos com horário dentro da janela do build. `BUILD_ID`
`rKqwMfItH6YYn6vFDdYOU`. A rota `/api/webhooks/asaas` consta nos quatro
manifestos exportados (`app-path-routes-manifest.json`,
`server/app-paths-manifest.json`,
`server/app/api/webhooks/asaas/route/app-paths-manifest.json`,
`routes-manifest.json`) e no arquivo compilado
`server/app/api/webhooks/asaas/route.js` (sha256
`528cc02e369a03a1d5b08f45f3ccb7d7ce05edf5f6fd2926d6c73166636a5ef5`); cópias
em `ev/artifacts/`. No ambiente só havia dois valores Supabase fictícios
(`*.invalid`), `NEXT_TELEMETRY_DISABLED=1` e o proxy; sem credenciais reais
nem token Sentry.

Isolamento:
- executor em rede `internal` nova, sem rota padrão, sem portas publicadas e
  sem socket Docker;
- proxy CONNECT próprio, em container separado do build, com política por fase
  (nome e porta exatos antes de resolver, recusa de IP literal e de endereço
  resolvido não público, TLS sem interceptação);
- instalação: somente `registry.npmjs.org:443`; build: somente
  `fonts.googleapis.com:443` e `fonts.gstatic.com:443`;
- DNS do executor direcionado a um sink local (NXDOMAIN, sem encaminhamento);
- controles positivos e negativos registrados em `ev/12-gate-prep.jsonl` e
  `ev/18-gate-build.jsonl`. O autoteste do classificador do proxy deu FAIL na
  primeira execução (bug do próprio script do laboratório), foi corrigido e
  retestado com PASS antes de qualquer uso. Não é prova de isolamento
  universal: conexão direta a IP literal falha por falta de rota, mas não fica
  registrada.
- Exceção de permissão: `NET_BIND_SERVICE` acrescentada só ao auxiliar de DNS
  novo, para escutar na porta 53.

Ressalvas: 36 diagnósticos `DYNAMIC_SERVER_USAGE` (uso de `cookies`) não
impediram o build, e a tabela final classifica essas rotas como dinâmicas.
Durante o build houve duas consultas DNS a `o1.ingest.sentry.io`, respondidas
com NXDOMAIN, sem conexão. Presença nos manifestos não é teste HTTP: nenhum
`next start`, requisição de entrada, Kong, deploy ou webhook. Vitest/pgTAP não
foram rodados nesta rodada, e este PASS não se estende a eles.

Encerramento: serviços por SIGTERM (exit 0) e executores de execução única
terminados sozinhos. Preservados os 20 containers `nfnb-fec37981-*`, o volume
`nfnb-fec37981-work` e as 2 redes. O inventário final registrou os sete
containers preexistentes ativos; isso não atesta imutabilidade dos dados
nem ausência de atividade nessas stacks.

## Prova HTTP mínima de entrada e roteamento (`nf-next-http-…-7e830e47`, 2026-11-01 UTC)

Resultado registrado: **PASS**, só para HTTP/roteamento e para os ramos não
financeiros exercitados. Executado em 2026-11-01 UTC com o worktree em HEAD
`93b15db`. O artefato executado é o build do `0426a46` (seção anterior),
reaproveitado sem rebuild; os insumos do build são idênticos entre `0426a46` e
`93b15db`. `BUILD_ID` `rKqwMfItH6YYn6vFDdYOU`, Next 16.3.6. Evidências:
`D:/Projetos/_recovery/nf-next-http-20261101T203310Z-7e830e47/` (`SHA256SUMS`,
55 arquivos conferidos, sha256
`27b0d5016ab956b01145fc6efc49691a1a2b3ffd427ea4a2056c0c52d204346e`).

Caminho exercitado: cliente HTTP (Node core, sem cookies, sem seguir
redirects) → `npm run start` (`next start`, produção) → proxy → route module →
handler. Isso vale só para os casos abaixo.

Artefatos e cópia:
- 27 checks de artefatos registrados como positivos (`ev/05-gateb.jsonl`),
  feitos com o volume do build montado só para leitura. O proxy compilado é
  `.next/server/middleware.js`, registrado como `/_middleware` de runtime
  `nodejs`. O literal Supabase fictício está nas chamadas compiladas do proxy
  e da rota, e `ASAAS_WEBHOOK_TOKEN` é lido em runtime.
- Completude registrada: 644 referências de chunks em 100 stubs, sem arquivos
  faltantes; a contagem não significa 644 chunks únicos.
- Ressalva metodológica: o check `proxy:getUser-call-present` só procura a
  string `getUser`, e o trecho registrado é uma mensagem do SDK, não o ponto
  de chamada `auth.getUser()`. Não é prova independente da chamada nem de
  execução do Auth. O comportamento do proxy é demonstrado pelas respostas
  HTTP. Não houve teste de Auth com sessão.
- Cópia para o volume novo `nfnh-7e830e47-run`, de onde o servidor executou.
  Manifesto de conteúdo da árvore `/app` (inclusive `node_modules` e `.next`):
  40.491 arquivos, 44 links (alvos registrados sem seguir, nenhum fora da
  raiz) e 4.121 diretórios, sha256
  `6d9f5e9a88ce58016882389b0a9f82759a0f38d3bcc68d77e01c0e3086cdef02`.
  Original e cópia são idênticos antes e depois da execução; 226/226 fontes e
  o lockfile conferem. A comparação cobre só essa árvore `/app`, não o volume
  inteiro.

Isolamento (14 checks de rede positivos, `ev/12-gates-eval.jsonl`):
- rede nova `nfnh-7e830e47-int`, `internal`, sem saída, sem proxy, sem portas
  publicadas e sem socket Docker;
- cliente e servidor registraram ausência de rota padrão e IPv6 desligado;
- TEST-NET:443 e gateway:80 foram sondados nos dois (`ENETUNREACH` e
  `EHOSTUNREACH`); gateway:53 foi sondado só pelo cliente;
- DNS do cliente e do servidor direcionado a um sink local (NXDOMAIN, sem
  encaminhamento). Exceção de permissão: `NET_BIND_SERVICE` só no sink, para
  a porta 53;
- consultas DNS: 0 no startup, 5 nos gates (todas com prefixo
  `nf-lab-gate-`), 0 durante a matriz e 0 depois dela.
- Ausência de DNS, isoladamente, não comprova ausência universal de
  conexões; considerar também os controles de rede registrados.

Falha de preparação registrada: a primeira subida do servidor saiu com exit 1
porque o npm recusou `/dev/null` usado ao mesmo tempo como `userconfig` e
`globalconfig` ("double-loading config"). Isso ocorreu antes do Next iniciar,
sem nenhuma requisição HTTP e sem consulta DNS. Foi corrigido com dois
arquivos npmrc vazios e distintos, num container novo.

Matriz (`ev/13-matrix.jsonl`, rc 0): **15 casos obrigatórios aprovados**,
mais o caso K opcional aprovado.
- 401 para token ausente ou incorreto (mesmo tamanho e tamanho diferente),
  inclusive com JSON inválido sem token (autenticação antes do parse);
- 200 `{"ok":true}` para os ramos não financeiros previstos (`{}` e o
  marcador de laboratório `NF_LAB_NOT_AN_EVENT`, que não é evento do Asaas);
- JSON inválido com token correto também retorna 200. É o comportamento atual
  observado, não uma recomendação de contrato;
- 405, com corpo vazio e sem `Allow`, para GET, PUT, PATCH, DELETE e HEAD;
- OPTIONS 204, com `Allow: OPTIONS, POST`;
- 404 para webhook inexistente;
- 307 para `/login` em caminho protegido;
- K opcional: 308 para a barra final.

Nenhum `Cookie` enviado e nenhum `Set-Cookie` recebido. Os seis cabeçalhos de
segurança estão presentes nas 15 respostas obrigatórias. Observação: o 308
opcional veio sem esses seis cabeçalhos; fica registrado como observação, não
como correção feita. O Sentry estava desabilitado, então os logs do handler
não foram observáveis.

Encerramento: o sink de DNS saiu com exit 0. O servidor saiu com exit 143
após SIGTERM, sem OOM; isso não é prova de shutdown gracioso. Os dez
containers novos estão parados, e o volume, a rede e as evidências estão
preservados. O inventário final registrou os sete containers preexistentes
ativos, o que não comprova imutabilidade dos dados deles.

Alcance: não prova a integração HTTP completa conflito→captura da 0090, nem
banco, PostgREST, Auth com sessão, Kong, TLS/CDN/Vercel, reenvio do Asaas,
eventos financeiros ou produção. Vitest, pgTAP, typecheck, lint e build não
foram repetidos nesta rodada.

## P1 -- integração HTTP real até a captura 0090 (`nf-0090-http-p1-…-42d28f01`, 2026-11-02 UTC)

Resultado: **PASS funcional; encaminhamento IPv4 não comprovado; aceite
integral da P1 pendente.** Executado em 2026-11-02 UTC, HEAD `d5c2fa0`, com
dados e credenciais fictícios. Evidências:
`D:/Projetos/_recovery/nf-0090-http-p1-20261102T002755Z-42d28f01/`
(`SHA256SUMS`, 457 arquivos, sha256
`33e8ccbaa02b2857cf2b6267e8ec6ce397a1b50618f29d5e7d10cf17cdde35c2`; exclui
`private/`).

Build novo do HEAD `d5c2fa0`, distinto do build histórico do `0426a46`:
`BUILD_ID` `vlzUBB8mKC14eIuiHZs5J`, Next 16.3.6/Turbopack, Node 22.23.2,
npm 10.9.8.

Caminho exercitado: cliente HTTP sem cookies → `next start` em produção →
proxy → handler original → SDK Supabase → gateway HTTP próprio `/rest/v1`
(remove o prefixo) → PostgREST 16.1 → PostgreSQL 17.6 pelo socket Unix →
conflito da 0089 → captura da 0090 → resposta HTTP. Nesta prova não houve
fetch shim nem chamada direta ao `POST()`. O gateway próprio **não é Kong** e
não comprova equivalência de plataforma.

Preparação e build:
- 228 fontes exportadas, iguais aos blobs do commit.
- Dependências Linux copiadas de `nfnb-fec37981-work` montado `:ro`, sem
  `npm ci`: 39.251 arquivos, 42 links e 3.922 diretórios. Os manifestos são
  iguais depois de uma normalização declarada dos prefixos de caminho e do
  registro da raiz.
- Build rc 0, sem OOM. A URL local do gateway está compilada no proxy e na
  rota; a anon key compilada é fictícia e não é JWT. As credenciais fictícias
  de serviço são fornecidas em runtime.
- Gates do build 19/19 (`ev/12-bgates-eval.jsonl`). Artefatos: 17
  verificações sem falha (`ev/15-gateb.jsonl`).
- Saída externa autorizada só para as fontes Google, só no build: 15 túneis
  (2 para googleapis e 13 para gstatic). Duas consultas a
  `o1.ingest.sentry.io` foram respondidas com NXDOMAIN
  (`ev/14-build-network-eval.json`).
- Os auxiliares de egress foram encerrados antes do runtime.

Banco e observação:
- Banco novo. Auth e Storage foram preparados pelos migradores antes da chain.
- Com o revoke prévio, 85 arquivos SQL com rc 0: as 82 migrations até a 0089,
  os grants exclusivos de teste e a 0090, aplicada uma vez
  (`ev/29-apply-summary.txt`). md5 do corpo da RPC 0090:
  `aae74be0daa44c7d31c03241e1c47fd6`.
- O preparador grava a fixture e a política; o observador é separado e faz
  só leitura. Foram seis sessões `postgres` independentes, todas em
  transação `READ ONLY` (`read_only=on` registrado em cada retrato), com PIDs
  distintos (`ev/obs-*.out`). O acesso como `postgres`/owner valeu só para o
  banco fictício do laboratório, sem alterar nenhuma policy do produto.

Matriz (`ev/42-matrix-eval.jsonl`): quatro casos, 60 verificações sem falha.
- **C0:** sem token → 401 `{"error":"unauthorized"}`; nenhuma requisição
  chegou ao gateway.
- **A, B e C** responderam 422 `{"error":"unprocessable_marketplace_event"}`,
  com o mesmo corpo de entrada nos três. Nenhum `Cookie` foi enviado e nenhum
  `Set-Cookie` foi recebido em nenhum dos quatro casos.
- **A:** 422. Sequência no gateway: GET de correlação 200; 0089 → 400 `P0001`
  `TERMINAL_OUTCOME_CONFLICT`; 0090 → 400 `P0001`
  `CONFLICT_CAPTURE_POLICY_MISSING`. Captura, janela e política vazias.
- **Preparação:** a política de laboratório (5 vagas, 31.536.000 s) foi
  inserida só pelo preparador. No retrato seguinte, antes de executar B, CF
  e WIN ainda estavam vazios.
- **B:** 422. A 0090 respondeu `recorded`, contagem 1, fotografia
  `single`/`both`/`completed`, uma vaga usada.
- **C:** 422. A 0090 respondeu `repeated`, mesmo UUID, contagem 2. Só o
  contador e a última observação mudaram, e a janela continuou com uma vaga.
- Em todos os casos: saque, ledger e marcas iguais ao baseline e
  `MFAILED=0`. O log de acesso do PostgREST tem 9 requisições, todas do
  gateway com o papel `service_role` (`ev/45-pgrst-access-matrix.txt`).

Topologia de runtime:
- `net-client`: cliente, Next e sink de DNS;
- `net-app`: Next, gateway e sink de DNS;
- `net-rest`: gateway e PostgREST;
- PostgreSQL sem rede, acessado pelo socket;
- todas as redes internas, sem portas publicadas;
- dois sinks de DNS separados, os únicos com `NET_BIND_SERVICE`;
- gates de runtime 36/36 na rodada 2 (`ev/r2/38-gates-eval.jsonl`), que é a
  referência final, feita depois da correção do IPv6.
- Os controles negativos foram testados por origem, IP e porta (por exemplo
  cliente → gateway:8000, Next → PostgREST:3000, TEST-NET:443 e os gateways
  das bridges). A conclusão é limitada aos pares de origem, IP e porta
  efetivamente testados.
- Zero consultas DNS durante a matriz não prova ausência universal de
  conexões.

**Lacuna material -- encaminhamento IPv4 não comprovado.**
- O probe (`lab/scripts/probe.js`) coletou rotas e IPv6, mas não leu
  `ip_forward` nem `conf/*/forwarding`. O avaliador
  (`lab/scripts/eval-gates-r2.js`) não verificou encaminhamento IPv4. Por
  isso, os 36/36 não cobrem esse requisito do pedido operacional.
- Uma conferência posterior (metadados Docker filtrados) registrou que o
  `HostConfig.Sysctls` dos containers originais do Next e do gateway tinha
  só o ajuste de IPv6, sem nenhuma configuração explícita de encaminhamento
  IPv4. Isso é configuração, não medição do valor efetivo durante a
  execução.
- Conclusão: o encaminhamento IPv4 histórico **não está comprovado**, e o
  PASS funcional não equivale ao aceite integral da P1. Não se infere o valor
  (0 ou 1) pelos padrões do kernel ou da VM, e não se afirma escape ou contato
  externo por falta dessa medição. Criar containers agora mediria outra
  execução e não recuperaria a informação que faltou.

Ocorrências de harness (sete, todas corrigidas sem alterar o produto):
1. caminho Windows no gate B;
2. pgsodium: chave fictícia montada somente leitura;
3. extração deslocada do heredoc do schema;
4. `env -i` no migrador do Storage;
5. ajuste de IPv6 (rodada 2 dos gates);
6. campos deduzidos incorretamente no avaliador. A correção usou as mesmas
   evidências, sem recoletar dados nem reenviar os casos;
7. credenciais fictícias ecoadas em logs de init salvos: dois logs públicos
   foram sanitizados, com três substituições por `<redacted:TIPO>`
   (`ev/47-redaction.txt`).

As tentativas falhas e os artefatos rejeitados foram preservados. Os valores
fictícios brutos continuam em `private/` e nos logs Docker preservados dos
containers db2 e db3.

Encerramento (`ev/43-shutdown.txt`):
- PostgreSQL: parado por `pg_ctl stop -m fast -w`. O container saiu com
  exit 0 e `OOMKilled=false`, e o log registra "database system is shut
  down".
- O `rc 137` foi da sessão `docker exec` que rodou o `pg_ctl`, não do
  container.
- Next: exit 143, que não prova shutdown gracioso.
- Demais serviços finais de runtime (gateway, pgrst2, rdns-client2 e
  rdns-app2): SIGTERM, exit 0.

Preservação final (`ev/44-final-verify.txt`):
- Os quatro manifestos `lab/out/build-app.manifest`,
  `lab/out/build-app-final.manifest`, `lab/out/run-app.manifest` e
  `lab/out/run-app-final.manifest` são iguais, sha256 comum
  `95cf34f229a3482fb28dac0d5649f3c777da4c408b90e2834ad1f7c2586b2a17`.
- Eles correspondem à árvore medida, com 40.491 arquivos, 44 links e 4.121
  diretórios, e não provam imutabilidade do volume inteiro.
- A origem `node_modules` também confere com o manifesto registrado.

Inventário final gravado em `ev/48-final-inventory.txt`, no momento da
execução (não é uma nova inspeção do daemon):
- 47 containers novos, parados;
- 8 volumes e 5 redes preservados;
- os sete containers preexistentes registrados ativos, sem atestar
  imutabilidade dos dados deles.

Alcance -- continua sem prova:
- Kong/equivalência de plataforma (P2);
- Auth com sessão e cookies; TLS, CDN e Vercel;
- reenvio do Asaas;
- política de produção e quem a grava; ordem de rollout; revisão de
  segurança;
- timeout e queda reais, pré-checagem real, capacidade esgotada e demais
  códigos. A exigência dessa cobertura adicional depende da avaliação de
  risco e da revisão de segurança; esta classificação não dispensa os testes
  que elas exigirem nem autoriza publicar.
Vitest, pgTAP, typecheck e lint não foram rodados nesta rodada.

## P2 reduzida -- Kong real com upstream fictício (`nf-p2-kong-real4-…-5dfcd0dc`, 2026-11-04 UTC)

Resultado: **PASS do ensaio reduzido real4 corroborado pelas evidências
salvas, dentro do escopo e das medições do harness.** Não é a P2 integrada.

Escopo: Kong real (imagem `public.ecr.aws/supabase/kong:2.8.1`, id
`sha256:1b53405d…f6d`) com o bloco `rest-v1` do template do Supabase CLI
renderizado com valores fictícios, um upstream fictício e um cliente (Node
da imagem postgres-meta, id `sha256:e7da2ab3…8c2`, sem executar o servidor
dela). Sem Next.js, SDK, PostgREST, banco ou Auth nesta rodada. Uma única
invocação do executor (`harness/run.mjs`, retorno 0, 18:45:40Z→18:45:47Z),
com no máximo uma criação e uma partida por papel.

Artefatos:
- pasta `D:/Projetos/_recovery/nf-p2-kong-real4-20261104T184348Z-5dfcd0dc/`,
  runId `5dfcd0dc`;
- `MANIFEST-conference.sha256` (81 entradas, exclui `restricted/`) sha256
  `6b19fb14e64dee277fefb8ad6c37e8062030b638ce2a61f356f855de4e95f89e`;
- `public/MANIFEST-public.sha256` (manifesto do executor, 5 entradas) sha256
  `be28e0914d48601276e10e9f38ce5783ef78e6afe9d25f92d1bb10c24a21c7b0`;
- baseline das fontes: `nf-p2-kong-config-compat-20261104T012108Z-f24febc5`
  (`MANIFEST-public.sha256` sha256
  `aa32cab8f55f613aa15e97b3503fa185dc936251de59e539c51272b20378481d`); as 52
  cópias e as 15 fontes de runtime conferem por hash.

Preparação, distinta da matriz real:
- regressão offline com guard, Docker falso e relógio virtual
  (`node --import ./test/guard.mjs --test --test-reporter=tap test/*.test.mjs`):
  192/192, 0 skips, retorno 0, guard 0 nas 18 linhas;
- `tools/prepare.mjs` (sha256 `3ad86188…dd50`): `prepare-ok`, retorno 0,
  autoteste do sanitizador 48 → 0;
- sonda de fontes: 15 arquivos de runtime idênticos à baseline, 0 acertos,
  `prepareInRuntimeSet=false`, controle negativo detectado.

Configuração verificada nos containers novos (inspect, `mismatches=[]` nos
três): healthcheck `NONE`, rootfs somente leitura, `cap-drop ALL`,
`no-new-privileges`, log `none`, restart `no`, sem portas publicadas;
upstream em `network none`, Kong e cliente no namespace do upstream novo;
binds somente leitura com origem na pasta nova; tmpfs do Kong conforme o
planejado; `KONG_ENV` conferido em memória.

Matriz (cliente, Kong e upstream só no loopback):
- CTRL0, CTRL1 e CTRL2 PASS; gate de namespace PASS antes e depois da matriz
  (só `lo`, sem rotas IPv4, listeners só em `127.0.0.1:19090` e `:8000`);
- T1–T4: 200 com resposta `test_only` do upstream, cada um encaminhado
  exatamente uma vez. No T1 o critério específico é `no-apikey-forwarded`,
  além dos checks comuns de encaminhamento; o Authorization vazio após trim
  foi registrado como observação e não é condição do PASS;
- T5: 404 do Kong, sem encaminhamento;
- T6: OPTIONS 200 com CORS, sem encaminhamento;
- contagens no upstream: CTRL0–CTRL2 e T1–T4 exatamente uma vez cada.

Encerramento salvo (`public/results.json`):
- cliente: saída natural, exit 0;
- Kong: SIGQUIT, exit 0, `OOMKilled=false`;
- upstream: SIGTERM depois dos dependentes, exit 0, `OOMKilled=false`;
- ledger completo, coletores DONE, sem pendências e sem escalada registrada.

Preservação, nos inventários gravados durante a execução (não é inspeção
atual): 122 → 125 containers, só os três IDs próprios acrescentados, linhas
preexistentes preservadas, redes e volumes iguais nos registros comparados.

Ressalvas mantidas:
- **DNS no desligamento:** o log sanitizado do Kong registra `[crit] … could
  not reschedule DNS resolver timer: process exiting` depois do SIGQUIT e do
  início do desligamento, com término posterior exit 0. Ressalva de
  desligamento sem impacto observado nos casos desta execução. Não se afirma
  ausência geral de erros nem que a mensagem seja sempre inofensiva.
- **Encaminhamento IPv4:** os snapshots do namespace (antes e depois)
  registram `ipv4Forward="1"`; o campo é observação, não predicado do gate.
  O PASS não significa forwarding desabilitado: o gate aprovou só seus
  critérios efetivos, entre eles apenas loopback e ausência de rotas IPv4 nos
  snapshots. Não se infere escape nem contato externo, e esta medição não se
  transporta para a P1 histórica.
- **Varreduras, cada uma com seu critério:** autoteste do sanitizador com os
  valores fictícios (48 → 0); fontes de runtime pela sonda (15 arquivos, 0
  acertos) e pelo executor (15 alvos, 0); evidências do executor (5 alvos, 0
  acertos). Numa varredura local posterior de `public/`, `evidence/` e
  `preflight/` com o critério de evidência, o único acerto foi a palavra
  estrutural `publishable` em títulos de testes do TAP offline, que não
  equivale a credencial vazada. Isso não autoriza afirmar zero ocorrências em
  todos os arquivos sob qualquer critério.

Histórico preservado: tentativas anteriores (real, real2, real3) e a primeira
tentativa real4 (`nf-p2-kong-real4-20261104T181356Z-116aa53e`, BLOCKED por
Engine indisponível, sem containers) continuam como evidência; a real3 parou
em verify-config pela ausência de `Tmpfs` no schema, corrigida na rodada
config-compat sem execução real.

Alcance -- continua sem prova: P2 integrada; PostgREST, ACLs e papéis reais;
equivalência cloud ou produção; mounts além do registrado (inspect e checks
do harness); ressalva IPv4 histórica da P1; ausência universal de bugs;
reenvio e idempotência do Asaas. Não libera publicação nem operação
financeira.

## 0091 -- isolamento do replay de reembolso (`nf-0091-refund-20261109`, 2026-11-09/10 UTC)

Evidências em `D:/Projetos/_recovery/nf-0091-refund-20261109/` (`logs/`,
`apply/`, `tests/`). Registro histórico da implementação inicial: posteriormente commitada LOCALMENTE em `daa2bd550f30975d805f0aa469630f986883fba7`. A correção final `07d7e70`, a integração à main e a validação de `58fdcc8` estão nas seções posteriores/no checkpoint acima; este registro não descreve a fonte atual nem comprova aplicação remota.

- Ambiente: três containers novos com imagens já em cache (sem pull):
  `-db` (`postgres:17.6.1.158`, network `none`) e os migradores reais
  `-auth` (`gotrue:v2.195.0`) e `-storage` (`storage-api:v1.69.0`), que
  compartilham só o namespace de rede do banco. Sem portas, mounts ou volumes;
  credenciais novas e fictícias.
- Chain: `revoke-api-privileges`, 82 migrations do checkout (sem
  `0000b`/`0000c`), `setup/service_role_platform_grants.sql` (só ensaio),
  0090 e, depois do RED, 0091 -- um arquivo por transação, todos rc 0.
- Teste `database/marketplace_refund_replay_isolation.test.sql` (17
  assertions, `authenticated` com claims; empresas diferentes, reserva
  incompatível, replay legítimo, super_admin, staff e ausência de efeito em
  pedidos/ledger/saldos). As claims passaram de `select set_config(...)` para
  `set local request.jwt.claims` só para eliminar saída fora do TAP; nenhuma
  assertion mudou e não é correção de produto.
- RED decisivo `red-2` (implementação da 0055): 12/17, falhas esperadas só
  em 3, 4, 5, 7 e 8 (`caught: no exception`). GREEN `green-1` (após 0091):
  17/17. RED2 e GREEN usaram o mesmo hash do teste daquela rodada (`47846ddf…`), anterior à ampliação para 19 assertions; não é o hash do teste atual.
  Regressões após 0091: `marketplace_payment_received_exceptions` 22/22,
  `service_role_payments_privilege` 18/18. TAP estrito (`tapcheck.awk`), sem
  stderr nem sessões residuais.
- Encerramento: `pg_ctl stop -m fast` como `postgres`; log confirma shutdown
  limpo; os três containers preservados com exit 0. O 137 registrado foi do
  `docker exec` auxiliar (encerrado junto com o container), não do servidor.
  Recursos antigos não foram tocados.

Não prova: equivalência integral com produção (bootstrap e grants auxiliares
são do ensaio; 0083–0088 ausentes), estado da função em produção, Vitest nem
build. A diferença `BOOKING_NOT_FOUND` × `IDEMPOTENCY_KEY_CONFLICT` pode
revelar a existência de uma chave, sem devolver dados do pedido; risco
residual aceito pelo usuário nesta versão (ver `TASKS.md`).

### Revalidação local adicional (`feat/transfer-conflict-capture-local`, 2026-11-24)

- Correção commitada LOCALMENTE em `07d7e70` e depois integrada por fast-forward
à main local, sem push, deploy ou SQL remoto. A RPC obtém advisory
transaction lock global por `idempotency_key` antes da leitura de replay; após
a vencedora confirmar, a concorrente compara empresa, reserva e parâmetros,
retornando replay legítimo ou `IDEMPOTENCY_KEY_CONFLICT`, em vez de escapar
como unique violation.
- O teste pgTAP foi ampliado para 19 assertions, incluindo diferenças de motivo
e override. Compatibilidade com pgTAP 1.3.3: o código SQLSTATE é tipado como
`char(5)` em `throws_ok`; a concessão de `USAGE` em `extensions` para
`authenticated` ocorre dentro da transação do teste e é revertida pelo
`ROLLBACK`.
- Resultado: pgTAP **19/19** em `nf_race_0091_d`; corrida real do runner
`e1,e2` **PASS** em PostgreSQL 17.6. `e1` recebeu o mesmo refund em replay;
`e2` esperou pelo advisory da chave e recebeu `P0001
IDEMPOTENCY_KEY_CONFLICT`. Uma refund, dois lançamentos de ledger com soma
zero, saldo inalterado; nenhum provedor financeiro foi chamado.
- O runner verificou o `prosrc` da função 0091 contra a worktree e registrou
`MATCH`; evidências em
`%LOCALAPPDATA%/Temp/nf-real-concurrency-0091-final-20261124T012956Z/conc-20261124T012957Z-b1b45b6b/`
(rodada final, horários em UTC). Os hashes das fontes e do harness dessa rodada
foram conferidos contra os arquivos atuais, sem divergências.
Fixtures foram commitadas somente no banco isolado e o volume foi preservado.
Harness simulado completo após a última mudança: **233 verificações, 0 falhas**
(`nf-harness-0091-final2-20261124T013021Z`, resultado registrado no terminal).
O encerramento limpo do container `nf-pgtap-0091-race-20261124-d-db` não foi
confirmado. A API do Docker ficou indisponível na primeira conferência; na
conferência posterior o container estava parado, exit 255 e sem OOM. Os últimos
100 registros consultados não mostraram confirmação do shutdown final. Isso
não invalida o PASS registrado nem prova corrupção; não reiniciar ou limpar o
laboratório para alterar essa evidência. Recursos preexistentes não foram alterados.
- Limite: o banco veio do dump estrutural local de 2026-11-07, não da cadeia
integral (0083–0088 continuam ausentes). Isso não valida produção, staging,
Asaas, integração HTTP ou migration remota; não autoriza merge, commit, push,
deploy nem operação financeira.

## Laboratório preservado -- não tocar

O ensaio de 2026-10-26 usou `D:/Projetos/_recovery/nf-pgtap-0089-20261026`
(`project_id` `nf-pgtap-0089-20261026`, portas 56322/56320). Esse diretório, o
container `supabase_db_nf-pgtap-0089-20261026` e os volumes
`supabase_*_nf-pgtap-0089-20261026` são evidência preservada. Este roteiro não
os reutiliza, não os reinicia, não os para e não os limpa.

## Escopo do roteiro

- Ensina **só** um ensaio novo e descartável. Não há reset, reutilização nem
  limpeza de laboratório existente. Para outro ensaio, escolha outro
  identificador (outro diretório, `project_id` e nomes); os anteriores ficam
  como estão.
- Tudo o que age está num **único bloco** (abaixo). Qualquer falha encerra o
  bloco antes da ação seguinte. A única finalização possível é parar o
  container cuja criação e identidade o próprio bloco comprovou.
- Se o bloco terminar com `PARE:`, não rode comandos manuais de recuperação:
  registre a mensagem e o estado, e recomece com outro identificador.

### Como o alvo Docker é fixado (e o que não está provado)

**Inferência, não fato comprovado.** A leitura estática do CLI instalado
(`node_modules/supabase/dist/supabase.js` e
`node_modules/@supabase/cli-windows-x64/bin/supabase.exe`, versão 2.114.0)
sugere que ele respeita `DOCKER_CONTEXT` em `db start` e `test db`: o wrapper
executa `supabase.exe`, a menos que `SUPABASE_CLI_BINARY_OVERRIDE` esteja
definida; o binário contém código que cria containers chamando o comando
`docker` e repassa `DOCKER_HOST`, `DOCKER_TLS_VERIFY`, `DOCKER_CERT_PATH`,
`DOCKER_CONTEXT`, `DOCKER_API_VERSION` e `DOCKER_CONFIG`, escolhendo o contexto
por `DOCKER_CONTEXT` e, na falta dela, pelo `currentContext` do `config.json`
do Docker, com `DOCKER_HOST` tendo precedência. O mesmo binário, porém, também
tem caminhos que encaminham comandos para `supabase-go.exe`, e a leitura não
determina qual caminho atende `db start` e `test db`. Não foi encontrada
evidência de que o CLI ignore o contexto, mas também não houve comprovação
operacional de que ele o respeite.

Por isso o bloco exige todas essas variáveis vazias, chama o CLI com
`DOCKER_CONTEXT` explícito e usa `docker --context` em todo comando Docker. A
conferência feita depois de `db start` -- o container novo precisa aparecer no
contexto validado, com a porta escolhida, ou o bloco para sem limpar -- pode
**detectar** uma divergência, mas **não impede** que o CLI já tenha criado
recursos em outro daemon.

**Execução não autorizada por este documento.** Rodar o roteiro exige
autorização específica e, antes dela, uma verificação operacional de que esta
versão do CLI direciona `db start` e `test db` ao endpoint validado (observando
também os demais daemons candidatos). A etapa que escreveu este texto não
autorizou nem fez essa execução.

## Bloco 0 -- identificadores (sem efeito colateral)

Shell esperado: **Git Bash** no Windows, na raiz do repositório. Troque o
identificador a cada ensaio; ele vira o nome do diretório e o `project_id`.

```sh
REPO="D:/Projetos/_recovery/nauticflow-asaas-main-20261023"
PARENT="D:/Projetos/_recovery"
PRESERVED_PID="nf-pgtap-0089-20261026"
PID="nf-pgtap-lab-AAAAMMDD-a"   # formato: nf-pgtap-lab-<8 dígitos>-<1 a 8 de [a-z0-9]>
DB_PORT=57322
SHADOW_PORT=57320
PG_VERSION="17.6.1.158"         # única fonte da versão: imagem inspecionada e versão gravada
DOCKER_CTX="desktop-linux"
DOCKER_ENDPOINT="npipe:////./pipe/dockerDesktopLinuxEngine"   # endpoint local esperado (Docker Desktop)
```

## Bloco único -- validar, criar, conferir, subir, testar, parar

```sh
(
set -euo pipefail
die() { echo "PARE: $*" >&2; exit 1; }
lc() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }

# --- 1. identificadores e portas, antes de qualquer interpolação ---
printf '%s' "$PID" | grep -Eq '^nf-pgtap-lab-[0-9]{8}-[a-z0-9]{1,8}$' || die "PID fora do formato"
case "$PID" in *AAAAMMDD*) die "troque o identificador de exemplo";; esac
[ "$(lc "$PID")" != "$(lc "$PRESERVED_PID")" ] || die "PID é o laboratório preservado"
for p in "$DB_PORT" "$SHADOW_PORT"; do
  printf '%s' "$p" | grep -Eq '^[0-9]{4,5}$' || die "porta '$p' inválida"
  [ "$p" -ge 1024 ] && [ "$p" -le 65535 ] || die "porta $p fora de 1024-65535"
  case "$p" in 54320|54321|54322|54323|54324|54329|55621|55622|56320|56322) die "porta $p reservada";; esac
done
[ "$DB_PORT" != "$SHADOW_PORT" ] || die "portas iguais"
printf '%s' "$PG_VERSION" | grep -Eq '^[0-9]+(\.[0-9]+){3}$' || die "PG_VERSION inválida"
IMAGE="public.ecr.aws/supabase/postgres:$PG_VERSION"

# --- 2. ambiente: nada pode redirecionar Docker ou o CLI ---
for v in DOCKER_HOST DOCKER_CONTEXT DOCKER_TLS_VERIFY DOCKER_CERT_PATH DOCKER_API_VERSION \
         DOCKER_CONFIG SUPABASE_CLI_BINARY_OVERRIDE SUPABASE_SERVICES_HOSTNAME; do
  [ -z "${!v:-}" ] || die "variável $v definida; abra um shell sem ela"
done
[ "$(lc "$(pwd -W)")" = "$(lc "$REPO")" ] || die "rode da raiz do repositório"
[ -x ./node_modules/.bin/supabase ] || die "CLI local ausente (não instale aqui)"
dk() { docker --context "$DOCKER_CTX" "$@"; }
ep=$(docker context inspect "$DOCKER_CTX" --format '{{.Endpoints.docker.Host}}') \
  || die "contexto $DOCKER_CTX inexistente ou docker falhou"
[ "$ep" = "$DOCKER_ENDPOINT" ] || die "contexto $DOCKER_CTX aponta para '$ep'"
sb() { env DOCKER_CONTEXT="$DOCKER_CTX" ./node_modules/.bin/supabase "$@"; }

# --- 3. destino: filho direto de PARENT, inexistente, sem link/junction ---
[ -d "$PARENT" ] && [ ! -L "$PARENT" ] || die "PARENT ausente ou é link"
PARENT_CANON=$(cd -P "$PARENT" && pwd -W) || die "não resolvi PARENT"
[ "$(lc "$PARENT_CANON")" = "$(lc "$PARENT")" ] || die "PARENT resolve para '$PARENT_CANON'"
W="$PARENT_CANON/$PID"
listing=$(ls -A "$PARENT_CANON") || die "não listei PARENT"
if printf '%s\n' "$listing" | tr '[:upper:]' '[:lower:]' | grep -qxF -- "$(lc "$PID")"; then
  die "já existe '$PID' em PARENT (qualquer caixa) -- escolha outro identificador"
fi
[ ! -e "$W" ] && [ ! -L "$W" ] || die "destino $W existe"

# --- 4. Docker: imagem exata, nomes e portas livres no contexto validado ---
dk image inspect "$IMAGE" >/dev/null || die "imagem $IMAGE ausente do cache -- não baixe"
names=$(dk ps -a --format '{{.Names}}') || die "docker ps falhou"
if printf '%s\n' "$names" | grep -qiF -- "$PID"; then die "já há container com $PID"; fi
vols=$(dk volume ls --format '{{.Name}}') || die "docker volume ls falhou"
if printf '%s\n' "$vols" | grep -qiF -- "$PID"; then die "já há volume com $PID"; fi
ports=$(dk ps -a --format '{{.Ports}}') || die "docker ps (portas) falhou"
net=$(netstat -an) || die "netstat falhou"
for p in "$DB_PORT" "$SHADOW_PORT"; do
  if printf '%s\n' "$ports" | grep -qE "[:.]$p->"; then die "porta $p mapeada por container"; fi
  if printf '%s\n' "$net" | grep -qE "[:.]$p[[:space:]]"; then die "porta $p em uso no host"; fi
done

# --- 5. criar o laboratório novo (mkdir sem -p falha se existir) ---
mkdir "$W" || die "mkdir $W falhou"
W_CANON=$(cd -P "$W" && pwd -W) || die "não resolvi $W"
[ "$(lc "$W_CANON")" = "$(lc "$PARENT_CANON/$PID")" ] || die "destino resolve para '$W_CANON'"
mkdir "$W/supabase" "$W/supabase/.temp" || die "mkdir da estrutura falhou"
cp -r "$REPO/supabase/migrations" "$W/supabase/migrations" || die "cópia de migrations falhou"
cp -r "$REPO/supabase/tests" "$W/supabase/tests" || die "cópia de testes falhou"
cp "$REPO/supabase/tests/setup/service_role_platform_grants.sql" \
   "$W/supabase/migrations/99990_test_setup_service_role_platform_grants.sql" || die "cópia do bootstrap falhou"
printf '%s\n' "$PG_VERSION" > "$W/supabase/.temp/postgres-version" || die "postgres-version falhou"
sed -e "s/^project_id = \"Nauticflow\"\$/project_id = \"$PID\"/" \
    -e "s/^port = 54322\$/port = $DB_PORT/" \
    -e "s/^shadow_port = 54320\$/shadow_port = $SHADOW_PORT/" \
    "$REPO/supabase/config.toml" > "$W/supabase/config.toml" || die "geração do config falhou"
sed -i '/^\[db.seed\]/,/^\[/ s/^enabled = true$/enabled = false/' "$W/supabase/config.toml" || die "seed falhou"

# --- 6. conferir o que foi gravado, imediatamente antes de subir ---
C="$W/supabase/config.toml"
got=$(awk -F' = ' '/^project_id = /{gsub(/"/,"",$2); print $2; exit}' "$C")
[ "$got" = "$PID" ] || die "project_id gravado é '$got'"
got=$(awk '/^\[db\]$/{s=1;next} /^\[/{s=0} s&&/^port = /{print $3; exit}' "$C")
[ "$got" = "$DB_PORT" ] || die "[db].port gravado é '$got'"
got=$(awk '/^\[db\]$/{s=1;next} /^\[/{s=0} s&&/^shadow_port = /{print $3; exit}' "$C")
[ "$got" = "$SHADOW_PORT" ] || die "[db].shadow_port gravado é '$got'"
got=$(awk '/^\[db.seed\]$/{s=1;next} /^\[/{s=0} s&&/^enabled = /{print $3; exit}' "$C")
[ "$got" = "false" ] || die "[db.seed].enabled gravado é '$got'"
[ "$(cat "$W/supabase/.temp/postgres-version")" = "$PG_VERSION" ] || die "postgres-version divergente"
# só existência; o conteúdo nunca é lido
[ ! -e "$W/supabase/.temp/linked-project.json" ] || die "workdir vinculado a projeto remoto"
for d in migrations tests/database tests/setup; do
  for f in "$REPO/supabase/$d"/*.sql; do
    cmp -s "$f" "$W/supabase/$d/$(basename "$f")" || die "cópia divergente: $d/$(basename "$f")"
  done
done
extra=$(comm -13 <(ls "$REPO/supabase/migrations" | sort) <(ls "$W/supabase/migrations" | sort))
[ "$extra" = "99990_test_setup_service_role_platform_grants.sql" ] || die "migrations a mais: $extra"
names=$(dk ps -a --format '{{.Names}}') || die "docker ps falhou"
if printf '%s\n' "$names" | grep -qiF -- "$PID"; then die "container com $PID surgiu antes do start"; fi

# --- 7. subir só o Postgres e comprovar que o container é deste ensaio ---
sb db start --workdir "$W" || die "db start falhou; nada será parado -- relate o estado"
cid=$(dk ps -aq --filter "label=com.supabase.cli.project=$PID") || die "docker ps (label) falhou"
[ "$(printf '%s\n' "$cid" | grep -c .)" = "1" ] || die "não há exatamente 1 container de $PID no contexto validado; nada será parado"
cname=$(dk inspect --format '{{.Name}}' "$cid") || die "inspect falhou"
[ "$cname" = "/supabase_db_$PID" ] || die "container inesperado '$cname'; nada será parado"
dk port "$cid" 5432 | grep -qE "[:.]$DB_PORT\$" || die "container não publica $DB_PORT; nada será parado"

# --- 8. testar e parar só o container comprovado acima ---
rc=0
sb test db --local --workdir "$W" "$W/supabase/tests/database" || rc=$?
dk stop "$cid" >/dev/null || die "não consegui parar $cid; relate"
[ "$rc" = "0" ] || die "pgTAP falhou (rc=$rc); container $cid parado, volume e diretório preservados"
echo "OK: ensaio $PID concluído; container parado, volume e diretório preservados"
)
```

## O que os testes provam e o que não provam

- `has_*_privilege` = só ACL. `lives_ok`/`is` depois de `set local role
  service_role` = execução real daquele caminho sob o papel.
- As funções da 0089 rodam no papel da sessão de teste, não sob `service_role`.
- Corridas entre sessões (DONE x FAILED, mesmo transfer id em dois saques) não
  são exercitadas aqui; ver `offline/` abaixo.

## Laboratório offline 0089/0090/0091/0092 (`offline/`)

Runners para um Postgres **já preparado e já em execução** (chain + bootstrap
aplicados antes, fora do harness). O harness nunca cria, inicia, reseta, para
nem reaplica migrations/grants. Só fala com o alvo via `docker exec ... psql`.

- `run-sequential.sh <rótulo>=<arquivo.sql> ...` -- arquivos pgTAP em ordem;
  para na primeira falha. Ex.: os três de `database/` ligados à 0089 e
  `offline/sql/aux_0089_service_role.test.sql` (RPC chamada sob
  `service_role`, com controle negativo de INSERT direto no ledger).
- `run-concurrency.sh --scenarios a1,a2,b1,b2,c1,c2,c3,d1,d2,e1,e2` -- duas sessões `psql`
  independentes (vencedor/perdedor, READ COMMITTED, papel definido por cenário)
  + observador owner. Exige ver a concorrente bloqueada pelo vencedor **no
  recurso esperado** antes do commit: a: xid + tuple em `marketplace_withdrawals`;
  b: advisory do transfer id; c: advisory de captura `(20038, 90)`; d: espera no
  xid do vencedor e tuple em `companies`; e: advisory de duas chaves da
  idempotência do refund. A/B usam `event_keys` distintas. O resultado/rollback/
  commit esperado é conferido por cenário. Fixtures fictícias novas por execução
  (token aleatório) são **commitadas** no laboratório e preservadas.
- `--scenarios c1,c2` (0090, captura de conflitos): política singleton gravada
  com capacidade 1 e `window_seconds` único por execução/cenário (janela nova).
  O perdedor tem de esperar no advisory de duas chaves `(20038, 90)`
  (`objsubid=2`), espaço distinto do lock por transfer id da 0089. `c1`: grupos
  distintos, perdedor `CONFLICT_CAPTURE_CAPACITY_EXCEEDED` e rollback. `c2`:
  mesmo grupo, perdedor retorna `repeated|2` e faz commit; a janela continua com
  1 vaga usada. A política, as janelas e os registros ficam commitados no
  laboratório como fixture local; o pgTAP da 0090
  (`database/marketplace_transfer_conflict_capture.test.sql`) apaga esse estado
  só dentro da própria transação, revertida no fim.
- `--scenarios c3` (0090): uma sessão só. Saque fictício já `completed` por
  `TRANSFER_DONE` (fixture commitada); `TRANSFER_FAILED` na 0089 tem de dar
  `TERMINAL_OUTCOME_CONFLICT`; a captura na MESMA transação tem de ser recusada
  com `25P02`; o rollback tem de ser confirmado e o observador confirma saque,
  ledger e marcas inalterados e nada capturado; só então a captura roda numa
  transação nova e faz commit. Prova separação no banco, não integração
  HTTP/PostgREST nem reenvio do Asaas.
- `--scenarios d1,d2` (0092 × 0030): usa IDs de cliente/assinatura Asaas
  sintéticos, sem chamar Asaas. `d1`: o vínculo vence; a concessão espera e
  retorna `company_asaas_linked`, sem alterar `paid_until` ou criar auditoria.
  `d2`: o trial vence; o vínculo espera e só então grava os IDs; confirma o
  vencimento de 168 horas e uma auditoria com motivo/duração. As fixtures são
  commitadas e preservadas somente no laboratório local. A validação do runner
  com fake não substitui executar estes cenários contra Postgres.
- `--scenarios e1,e2` (0091, criação de pedido de reembolso): as sessões usam
  `authenticated` e claims de um admin fictício da empresa; o perdedor precisa
  aguardar no advisory lock calculado a partir da chave idempotente. `e1` repete
  a mesma chave/reserva/motivo e exige o mesmo ID com `is_replay=true`; `e2`
  concorre com motivo divergente e exige `P0001 IDEMPOTENCY_KEY_CONFLICT` e
  rollback. O observador verifica uma única refund, dois lançamentos de refund
  com soma zero e saldo do operador inalterado. Não chama o provedor de pagamento;
  fixtures ficam commitadas no laboratório local. O harness fake valida só o
  controle do runner, não a RPC nem o comportamento do PostgreSQL.

Alvo (todas obrigatórias; faltou uma, o runner recusa antes de agir):
`NF_LAB_CONTEXT`, `NF_LAB_ENDPOINT`, `NF_LAB_CONTAINER`, `NF_LAB_CONTAINER_ID`
(64 hex), `NF_LAB_VOLUME`, `NF_LAB_DATABASE` e `NF_LAB_DB_USER` (nomes simples
confirmados),
`NF_LAB_CONFIRM` (= repetição do ID, confirmação explícita) e `NF_EVIDENCE_ROOT`
(absoluto, existente, fora do repositório).
O runner recusa nome que resolva para outro ID, `network` diferente de `none`,
porta publicada, volume divergente e container parado.

Critérios de PASS (qualquer falha => `FAIL`; sinal => `INTERRUPTED`; exit != 0):
- arquivo pgTAP: cliente com exit 0 **e** TAP estrito (`lib/tapcheck.awk`:
  um plano antes dos testes, numeração exata, stderr vazio, nenhuma linha
  desconhecida, nenhum `not ok`/`Bail out!`/`# Looks like`; TODO/SKIP contados
  à parte e reprovam);
- nenhuma sessão desta execução restante;
- commit do vencedor, rollback do perdedor e consultas do observador
  confirmados;
- cada sessão concorrente: `wait` do processo local = 0, cliente com pid
  registrado e confirmado encerrado, rc do cliente = 0 (registrados em
  `sessions/index.txt`);
- toda evidência obrigatória gravada (diretórios, `obs/`, `provenance/`,
  hashes, rc dos testes, `run.log`, `RESULT`). Falha de gravação => `FAIL`. Se
  nem `RESULT` puder ser gravado: exit 3, diagnóstico em stderr e nenhum
  anúncio de resultado. O anúncio `RESULT: PASS` só sai depois de `RESULT` e
  `run.log` gravados.

Sessões residuais: a **detecção** usa os nomes desta execução (lista exata e
também o prefixo `nf0089-<token>-`, para pegar sessões que o runner não chegou a
registrar). O **encerramento** nunca usa prefixo: só atinge backend com pid +
`application_name` + `backend_start` registrados pela própria execução.
Encerrar é tentativa; só uma nova observação sem linhas confirma a limpeza (e a
execução continua `FAIL`). Se o observador falha, o estado fica registrado como
desconhecido.

Em erro ou sinal, o `trap` faz rollback confirmado de cada sessão aberta, fecha
descritores e espera os processos locais (prazo 10s). Se não terminarem, o
runner envia TERM e depois KILL só aos pids que registrou (cliente, depois o
processo local) e confere de novo. Isso não alcança descendentes do cliente nem
o `psql` dentro do container; para o servidor vale o encerramento de backend
acima.

Cobertura dos testes do harness quanto a sinais: **só SIGTERM** no runner de
concorrência (cliente simulado). SIGINT, sinais no runner sequencial e árvores
de descendentes não foram testados.

Cada execução cria `NF_EVIDENCE_ROOT/<seq|conc>-<UTC>-<token>/` (nunca
sobrescreve): `RESULT`, `run.log`, `provenance/` (versão e hashes do harness,
HEAD/status, hashes das fontes, migrations **disponíveis** -- não prova de
aplicação --, `applied-evidence.txt`, definições/owners/ACLs/grants,
identidade do laboratório), `obs/` (SQL exato, saída e rc de cada observação),
`tests/` e `sessions/`.

`applied-evidence.txt` compara o corpo (`prosrc`) de cada função da 0089 no
catálogo com o arquivo da **worktree** (linha `SOURCE`: sha256, HEAD e se a
migration difere do HEAD). `MATCH` exige exatamente uma função com o nome, no
schema `public` (com ou sem `public.` no `regprocedure`), com a assinatura
esperada e o mesmo md5. Owner/ACL ficam em linhas `RECORDED`: são registrados,
não comparados. A linha `HISTORY` lembra que isso não prova o histórico de
aplicação nem os demais comandos da migration.

`applied-evidence-0091.txt` faz comparação separada do `prosrc` de
`create_marketplace_refund_request(uuid,text,text,integer,text)` com o corpo da
função extraído da migration 0091 da **worktree**. Exige uma assinatura e um md5
iguais; owner/ACL e contexto da função são registrados no catálogo, não
comparados. Igualdade do corpo não prova que a migration inteira ou os grants
foram aplicados, nem que a cadeia anterior está completa.

Testes do harness (sem banco; cliente simulado):
`HARNESS_TEST_WORK=<dir novo> offline/harness-tests/run-harness-tests.sh all`
(grupos `tap`, `seq`, `conc`, `trial`, `evid`, `close`, `catalog`; `conc` inclui `c1`/`c2`,
`c3`, `d1`/`d2`, `e1`/`e2` e negativos para bloqueios em recurso/chave errados;
`trial` cobre d1/d2, bloqueio ausente, lock em relação incorreta e argumentos
inválidos, sempre com cliente simulado.)
`catalog_capture` compara as funções da 0089; `catalog_capture_0091` confere o
corpo da RPC de refund. `0030`, `0090`, `0092` e os testes pgTAP entram em
`sources.sha256`, que identifica os arquivos-fonte, mas não compara as
respectivas definições com o catálogo do banco. `evid` injeta falha de
gravação plantando um diretório no caminho de destino dentro do run
descartável do teste (não enche disco nem muda permissões). `catalog` roda o
`catalog_capture` real contra a migration da worktree, só com o observador
substituído. O grupo `legacy` reproduz os defeitos do runner histórico de
2026-10-28 numa cópia e **deve falhar**. Os grupos `evid`, `close` e `catalog`
foram vistos falhar antes da correção. Nem todo caminho dos demais grupos tem
registro RED comportamental: algumas falhas registradas antes ocorreram só
porque o arquivo ainda não existia.

Limites: inventário igual demonstra igualdade dos campos registrados, não
ausência de mudança em dados/volumes; fixtures inserem saques direto (sem saldo
real); nada disto valida produção, grants remotos ou o Asaas.

## 0093 em Supabase local descartável (2026-12-02)

- Fonte: main local `b090ec4` + alterações não commitadas da 0093 (migration,
  `database/marketplace_refund_finalize.test.sql`, rota do webhook).
- Ambiente: cópia de `supabase/` num diretório temporário, `project_id`
  `nf0093-lab`, `supabase start` via Docker Desktop (sem `--linked`, sem projeto
  remoto), `setup/service_role_platform_grants.sql` copiado como
  `99990_*`. Chain aplicada até 0093 (0083–0088 seguem ausentes). Dados
  fictícios, cada suíte em transação revertida.
- Primeira rodada: 36/37 — o teste 21 esperava `manual_review_created` no
  reenvio do evento com `provider_refund_id` divergente; o comportamento real
  (`no_op`, reencontra a linha manual_review pelo mesmo id) é o correto.
  Corrigida só a expectativa do teste.
- Rodada final `supabase test db supabase/tests/database`: **330/330 PASS**,
  `marketplace_refund_finalize` 37/37. Rodar a pasta `tests/` inteira inclui
  `setup/` como suíte sem plano (`No plan found`) — artefato do harness, não
  falha de migration.
- Não executado nesta rodada: controle negativo contra a chain sem 0093,
  corrida real em duas sessões, build. Stack local encerrada ao fim
  (`supabase stop --no-backup`). A corrida real 0094 × 0093 foi executada
  depois -- ver a seção seguinte.

## Corrida 0094 × 0093 com o mesmo `provider_refund_id` (`offline/race-0094-0093-refund-id.sh`, 2026-12-03)

Teste de regressão de duas sessões `psql` reais para
`mark_marketplace_refund_processing` (0094) × `reconcile_marketplace_refund_webhook_event`
(0093), funções reais chamadas como `service_role`, dados fictícios.

- Onde rodar: **só num laboratório novo e descartável, criado para este
  teste**. O preflight não comprova que um banco existente pode ser apagado:
  ele confere um conjunto de tabelas (abaixo) e recusa se achar dados nelas,
  mas não enxerga Storage nem outros schemas e não sabe se alguém precisa
  daquele stack. Por isso o bloco abaixo não reseta nada, e o script também
  não apaga nem reseta. Decidir que um stack existente é descartável é
  responsabilidade de quem roda, fora do script e fora deste bloco.
- Comando (Bash, na raiz do repositório, no laboratório novo). O `&&` só
  executa o teste se o preflight (só leitura) sair com rc 0; confira o destino
  impresso:
  ```
  NF_RACE_LAB_DISPOSABLE=1 bash supabase/tests/offline/race-0094-0093-refund-id.sh --preflight &&
  NF_RACE_LAB_DISPOSABLE=1 bash supabase/tests/offline/race-0094-0093-refund-id.sh
  ```
  rc 0 = todas as verificações ok; rc 1 = falha; rc 2 = recusa. Se o preflight
  recusar por dados, aquele stack não é um laboratório novo: não rode o teste
  nele.
- Destino fixado e recusas (rc 2, antes de gravar qualquer coisa; valem para
  `--preflight` e para a execução):
  - `DOCKER_HOST` definido (qualquer valor, inclusive vazio). O contexto é lido
    uma vez (`NF_RACE_DOCKER_CONTEXT` ou `docker context show`) e todas as
    chamadas seguintes usam `docker --context <contexto>`; o endpoint precisa
    ser `npipe://` ou `unix://`; contexto inexistente é recusado.
  - Toda chamada `docker` passa por GNU `timeout` (sondagens e guardas:
    `NF_RACE_DOCKER_TIMEOUT`, padrão 20s, só dígitos e diferente de zero --
    `0`, `00`, `000`... são recusados, porque para o GNU `timeout` zero
    desliga o limite; sessões, C1 e reenvios: 75s); Docker
    que não responde vira recusa (rc 2) ou cenário reprovado, nunca espera
    indefinida. Sem GNU `timeout` o script recusa.
  - container `supabase_db_<project_id de supabase/config.toml>` inspecionado
    uma vez: em execução, nome exato, imagem `[public.ecr.aws/]supabase/postgres:<tag>`,
    `com.supabase.cli.project` igual ao `project_id` e
    `com.supabase.cli.workdir` igual ao diretório deste repositório (sem
    distinção de caixa só no Windows). Todos os `docker exec` usam o **ID**
    inspecionado (64 hex), não o nome: um container trocado depois da
    inspeção não recebe comandos.
  - `psql` dentro do container pelo socket local (`-h /var/run/postgresql
    -d postgres`), com `PGSERVICE`/`PGHOST`/`PGHOSTADDR`/`PGPORT`/`PGDATABASE`/
    `PGUSER`/`PGOPTIONS` do container removidas; o banco precisa responder com
    `inet_server_addr()` nulo (socket), `current_database() = postgres` e
    isolamento padrão `read committed` (o portão depende dele). O preflight
    imprime contexto, endpoint, container, imagem, workdir e
    `system_identifier`.
  - sem `NF_RACE_LAB_DISPOSABLE=1` (declaração explícita de laboratório
    descartável, exigida também no preflight), ou sem 0093 e 0094 aplicadas.
  - dados a preservar: o banco precisa ter zero linhas em `companies`,
    `clients`, `reservations`, `payments`, `marketplace_refunds`,
    `marketplace_ledger_entries` e `auth.users`, e não ter o schema
    `race_lab`. Se a contagem falhar ou vier ilegível, também recusa (não há
    "ok" sem a confirmação). O projeto não tem seed, então um laboratório
    novo passa.
  - Limite: a combinação acima reduz o risco de rodar fora do laboratório, mas
    não prova que um banco nunca terá dados reais; um socket local encaminhado
    para outro daemon não é detectável pelo script.
- Persistência: os dados fictícios e o schema `race_lab` (portão)
  **ficam no laboratório**: depois da execução ele está sujo e não serve para
  pgTAP nem para outra execução (o script recusa rodar de novo no mesmo
  banco); descarte-o e use outro laboratório novo.
- Sincronização (caminho de sucesso): a sessão 1 executa a operação e fica no
  portão `race_lab.gate` com a transação aberta (`begin isolation level read
  committed`). As sessões têm `application_name` com um token desta execução e
  são identificadas por pid. O portão só é aberto depois de comprovar:
  - R1–R4: a sessão 2 está em `wait_event_type = Lock`, o pid da sessão 1 está
    em `pg_blocking_pids` e a trava aguardada em `pg_locks` é
    `transactionid:<xid da sessão 1>:ShareLock` (impressa como "trava
    observada"). Isso prova a espera pela transação da sessão 1 (linha
    gravada/travada por ela), não qual trava consultiva do fluxo foi tocada.
  - R0 (controle, reservas diferentes): a sessão 2 conectou, terminou e saiu
    com rc 0 **enquanto** a sessão 1 continuava no portão.
  - Caminho de falha: se uma comprovação falha, o portão é aberto só para
    encerrar o cenário, que fica reprovado (o resultado posterior não conta
    como prova de sobreposição).
- Limites de tempo e saída: `lock_timeout` 20s e `statement_timeout` 45s em
  todas as sessões; portão 30s (`RACE_GATE_TIMEOUT`); 60s de espera por
  processo (ao estourar, a sessão é encerrada e o cenário reprovado) e 75s de
  `timeout` no próprio `docker exec`; sondagens com `statement_timeout` 10s,
  `timeout` do Docker e prazo total. Os códigos de saída de todos os processos
  são conferidos (rc 0 esperado em R0–R4 e nos reenvios; C1 exige rc != 0).
- Limpeza na saída (normal, falha, `TERM` ou `INT`): abre os portões, tenta
  encerrar as sessões desta execução, espera os processos em segundo plano
  registrados e encerra os que restarem (com os filhos), e imprime
  `# limpeza: sessões desta execução restantes=N processos locais
  restantes=M`. Se N ou M não for 0, a execução falha (rc 1 se ia passar).
  **Limitação: a limpeza de processos é tentativa, não comprovada.** A linha
  mostra só o que o script contou: as sessões são contadas antes de encerrar
  os processos locais e não são recontadas depois; o `ps` sem `-W` não vê
  processos nativos do Windows (`docker.exe`) e uma falha do `ps` vira 0; o
  `wait` final não tem prazo nem passa a `KILL`; e não está provado que o
  `psql` dentro do container termina quando o cliente `docker` é morto pelo
  `timeout`. Os resultados do G4 abaixo são de uma execução, não uma prova.
- Cenários: R1–R3 (0094 grava o id sem confirmar × webhook REFUNDED /
  IN_PROGRESS / DENIED do mesmo id) conferem o retorno, os pedidos da reserva
  e **os lançamentos da reserva inteira** (qualquer `reference_id`). R4 (ordem
  inversa: webhook conclui sem confirmar × 0094 com o mesmo id; depois reenvio
  do webhook e nova chamada da 0094) compara pedido (hash da linha
  obrigatoriamente lido) e lançamentos da reserva antes e depois de cada passo
  e prova que a 0094 concorrente não gravou (`updated_at` igual ao início da
  transação do webhook). C1: chamada inválida com rc != 0 e
  `INVALID_REFUND_EVENT_TYPE`.
- Rodada 10 (TDD, harness offline fora do repositório, 2026-12-03): `docker`
  e `supabase` falsos que só registram a chamada e falham; nenhum Docker real,
  banco ou reset foi tocado.
  - RED contra a versão anterior: **16 ok / 16 falhas** -- `00`, `000` e
    `0000000000` passavam da validação e chegavam ao `docker`; `db reset` no
    bloco copiável e no cabeçalho; sem o aviso de laboratório novo e sem a
    limpeza como limitação.
  - GREEN: **32/32** -- `0`, `00`, `000`, `0000000000` recusados (rc 2) sem
    nenhuma chamada a `docker` ou `supabase`; controles `5`, `007` e `20`
    passam da validação; bloco e cabeçalho sem `db reset`.
  - Teste completo, pgTAP e Vitest **não** foram rodados nesta rodada (só
    script e README mudaram; nenhuma consulta ao banco mudou).
- Proteções testadas (TDD, harness de teste fora do repositório, 2026-12-03),
  com preflight antes de cada reset:
  - RED contra a versão anterior do script: **7 ok / 8 falhas** -- Docker
    travado (shim de teste que trava `docker exec`) estourou o limite externo
    de 60s (rc 124); `exec` pelo nome do container e uma chamada sem
    `--context`; preflight com dados e preflight sem conseguir contar
    (`payments` renomeada só no laboratório) saíram com "ok" rc 0; sem a linha
    de confirmação da limpeza após `TERM` no meio do R1.
  - GREEN: **15/15** -- preflight vazio ok; Docker travado recusado em < 30s
    (`NF_RACE_DOCKER_TIMEOUT=5`); todos os `exec` com ID de 64 hex e
    `--context`; `TERM` no meio do R1 sai em < 30s com rc != 0, confirma
    `restantes=0`/`restantes=0`, sem sessões `race%` no banco e com o número de
    `docker.exe` de volta à linha de base; preflight com dados e sem contagem
    recusados (rc 2).
  - Teste completo só depois de preflight ok no banco recém-resetado: **64/64**,
    limpeza `0/0`; preflight logo depois recusou (43 linhas de dados do
    teste). pgTAP 369/369, Vitest 414/414. Migrations não alteradas.
  - Não exercitado: contexto Docker remoto real; um socket local encaminhado
    para outro daemon continua indetectável.
- Resultados da rodada anterior (Supabase CLI 2.114.0, Docker Desktop,
  contexto `desktop-linux`, preflight antes de cada reset):
  - Recusas exercitadas (todas rc 2, sem gravar): `DOCKER_HOST=tcp://…` e
    `DOCKER_HOST=npipe://…`, `DOCKER_CONTEXT` inexistente, cópia do script com
    `project_id` de outro projeto (container inexistente), cópia com o mesmo
    `project_id` em outro diretório (workdir divergente), sem
    `NF_RACE_LAB_DISPOSABLE`; segunda execução no mesmo banco (rodadas
    anteriores). Não exercitado: contexto Docker remoto real.
  - RED de resultado (conciliação anterior à correlação exata refeita,
    aplicada só no laboratório via `psql`): **56 ok / 8 falhas**, só nos
    resultados de R1–R3; espera, trava `transactionid`, sobreposição do R0 e
    rcs ok.
  - RED de mutação (só no laboratório: 0094 tocando `updated_at` na repetição
    com o mesmo id + gatilho que grava lançamento extra na reserva com outro
    `reference_id`): **58 ok / 6 falhas** -- lançamentos da reserva em R1/R4,
    "0094 concorrente não gravou" e "pedido idêntico antes/depois da nova
    chamada da 0094".
  - GREEN com a 0093/0094 atuais: **64/64**; nenhuma sessão da execução
    restante no banco. pgTAP `tests/database` 369/369 e Vitest 414/414 na
    mesma rodada. Arquivos de migration não alterados.
  - Não forçado: falha do controle R0 (sessão 2 bloqueada) e estouro dos
    limites de tempo.
- Rodada anterior (sincronização por `pg_sleep`, depois portão sem pids/limites):
  RED 10 falhas / GREEN 17/17; depois RED 29 ok / 10 falhas / GREEN 39/39.
  Revisão Codex apontou R0 aprovável antes da conexão da sessão 2, sessões por
  nome fixo, falta de limites de tempo, destino do `psql` não fixado e R4 sem
  estado antes/depois -- tratados acima.
- Limites: não cobre a criação real de pedidos (0091) nem o adapter do Asaas.
- Decisão pendente (não tratada aqui; revisão Codex de 2026-12-03): com o
  pedido ainda sem id, um webhook com id `X` diferente do que a iniciação
  (0094) gravará como `Y` pode ser associado pela regra do único aberto e
  concluir/avançar o pedido; depois a 0094 com `Y` devolve o estado real
  (`completed/X`) ou leva um pedido em aberto a `manual_review`. Se a 0094
  gravar `Y` antes, o webhook `X` vira `manual_review`. O resultado depende de
  quem grava primeiro; trava de reserva na 0094 só ordenaria as transações.
  Fechar exige decisão de produto (ex.: não associar pela regra do único
  aberto enquanto o pedido aguarda a iniciação).

## 0096 em Supabase local descartável (2026-12-03)

`marketplace_withdrawal_release_columns.test.sql` chama as funções REAIS
`request_marketplace_withdrawal` (como `authenticated`, com
`request.jwt.claims`) e `release_marketplace_reservation_balance` (como
`service_role`), com dados fictícios, numa transação revertida. Cada chamada
é capturada por um helper que guarda o resultado ou o erro (a falha desfaz só
a própria chamada).

- Fixture: a saída fica com horário no futuro e status `encerrada` porque o
  gatilho da 0014/0073 proíbe criar saída no passado; a liberação confere o
  status da saída e o `service_at_snapshot` do pagamento (3 dias atrás).
- RED contra a cadeia sem a 0096: **27/41 falhas**, todas `column reference
  "status"/"reservation_id" is ambiguous` ou consequência.
- GREEN com a 0096: **41/41**; com o teste de alertas da 0095 (dois asserts de
  catálogo passaram a procurar o texto qualificado `mr.`): 154/154.
- Suíte completa em laboratório recriado do zero com a 0096 na cadeia:
  **564/564**. Vitest 426/426; `tsc` ok.
- Não cobre: estorno `processing` × saque, segunda reserva da mesma empresa,
  handler `unique_violation` da liberação, mesma chave de saque em outra
  empresa, `FORBIDDEN`, `DEPARTURE_NOT_CONCLUDED`, `RELEASE_NOT_YET_DUE`,
  concorrência real, produção.

## 0097 em Supabase local descartável (2026-12-03)

- pgTAP: `departure_finalized_guard.test.sql` (26) e
  `departure_delete_release_lock.test.sql` (21). RED da ordem das travas: 2
  falhas em 21; GREEN 47/47; suíte inteira **611/611** em laboratório
  recriado do zero.
- Concorrência real (duas sessões psql, funções reais, dados fictícios):
  `supabase/tests/offline/race-0097-release-lock.sh`, mesmas guardas e portão
  de `race-0094-0093-refund-id.sh` (só laboratório local novo e vazio,
  `NF_RACE_LAB_DISPOSABLE=1`; deixa `race_lab` e fixtures -- descarte o
  laboratório). Cenários X1-X6 (saída/reserva x liberação), X7a-X7d (exclusão
  da empresa inteira x liberação; X7c/X7d alargam a janela com uma sessão 0
  que segura, sem commit, a mesma chave única e desfaz) e X8 (reserva muda de
  empresa durante a espera). RED 10 falhas (deadlock em X7c/X7d); GREEN
  **78/78**, sem deadlock.
- Limites: a instrumentação prova o ciclo, não a frequência; asserção de
  ordem do pgTAP baseada em `strpos` (pode casar comentário); X8 não confere o
  `company_id` gravado antes do portão nem exige o ponto exato da recusa, e só
  cobre reservas que podem trocar de empresa (a 0080 bloqueia a troca em
  reservas do marketplace). Nada remoto.

## 0098 em Supabase local descartável (2026-12-03)

- Fonte: main local com as alterações não commitadas 0093-0098. Laboratórios
  `nf0098-lab-a/b/c`: cópia de `supabase/` no diretório temporário da sessão,
  `project_id` e portas próprios (`db` 57432, `shadow` 57430), seed
  desligado, `supabase db start` (sem projeto vinculado),
  `setup/service_role_platform_grants.sql` como `99990_*`. Para
  `staging_trial_atomic_grant` rodar, `grant select on public.admin_audit_log
  to service_role` aplicado só no laboratório (suporte auxiliar, não produto).
  Dados fictícios; os três laboratórios foram parados com `--no-backup` e o
  volume `supabase_edge_runtime_*` restante foi removido; nenhum container ou
  volume `nf0098` ficou.
- pgTAP `marketplace_releasable_list.test.sql` (54): RED -- sem a 0098 a
  função não existia; numa sonda com as mesmas fixtures, a liberação da 0097
  liberou a reserva com empate de `created_at` em que o `failed` tem o id
  maior. GREEN 50/50 no laboratório a; reforço pedido pelo Codex (estorno
  `processing`, estorno aberto em pagamento antigo da reserva, exigir chamada
  sem erro nas páginas vazias) → 54/54.
- Suíte inteira: **661/661** no laboratório b e **665/665** no laboratório c,
  ambos recriados do zero com a 0098.
- Mutações provisórias da lista, só no laboratório c (sem `processing`;
  estorno filtrado por `payment_id`): 8 falhas em 54 cada; com a 0098
  original reaplicada, PASS.
- Concorrência: `offline/race-0097-release-lock.sh` no laboratório b, com a
  0098 aplicada e a liberação com `p.id desc` conferida no banco: **78/78**,
  `pg_stat_database.deadlocks` 0. Rodado antes do reforço, que mudou só o
  pgTAP. O preflight do script ainda exige só 0096/0097.
- Limites: a lista é global, então o pgTAP supõe banco sem outras reservas
  elegíveis (rodar em laboratório novo, não depois do race); saldo acima de
  `int` anunciado pela lista e recusado pela liberação (achado baixo do
  Codex, não aplicado); nada remoto.
