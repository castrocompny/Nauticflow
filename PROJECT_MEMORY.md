# NauticFlow — Memória operacional

## Fonte de verdade

Código, migrations, testes, contrato da API e estado real da infraestrutura têm prioridade. `DOCUMENTACAO.md` é valioso, mas contém histórico extenso e trechos que podem estar desatualizados; não usar sozinho para afirmar o estado atual.

## Decisões duráveis

- Isolamento entre empresas é responsabilidade do banco com RLS, reforçada no servidor.
- Regras críticas de capacidade, vagas, passageiros e agenda devem existir no PostgreSQL.
- O fluxo central é Embarcação → Passeio → Saída → Reserva → Passageiros → Manifesto/Voucher.
- ToursFlow é marketplace separado que consome a API pública do NauticFlow.
- Produção e Sandbox do Asaas são ambientes diferentes; não afirmar cobrança real sem confirmar configuração e webhook de produção.
- Migrations devem ser aplicadas/verificadas conscientemente no ambiente correto.
- Mudanças normais devem passar por preview antes de `main`; segurança urgente pode exigir exceção.
- Política do marketplace: ToursFlow é dono; o NauticFlow persiste snapshot imutável na reserva, gravado só no INSERT pela RPC e protegido por trigger + CHECK (migration 0080). A política fica fora do fingerprint de idempotência; replay com política diferente é `409 MARKETPLACE_POLICY_CONFLICT`; reserva sem snapshot nunca recebe um depois do fato.
- Idempotência do marketplace depende de a reserva continuar `source='marketplace'` com a mesma key/fingerprint (índice parcial). Por isso a 0080 congela `source`, `idempotency_key`, `request_fingerprint` e `company_id` dessas reservas e bloqueia DELETE (só cancelamento lógico; exclusão da empresa inteira continua em cascata). Campos operacionais (status, outcome, valores, saída, cliente) seguem editáveis.
- Criação de reserva marketplace é autorizada por marca transacional (GUC local `nauticflow.marketplace_booking_insert` = txid + Idempotency-Key, definida e limpa só pelo núcleo `create_marketplace_booking_internal`) + `current_user` = dono do núcleo. Nova RPC que precise criar reserva marketplace deve passar pelo núcleo, nunca inserir direto.
- Snapshot da política é canônico: a rota apara com `trim()` e conta code points (`Array.from`); o banco exige a mesma forma (mesmo conjunto de whitespace do JS). NUL em qualquer string do corpo é `400`.
- A assinatura antiga de `create_marketplace_booking` (10 parâmetros) continua liberada para `service_role` durante a transição da 0080; revogar só em migration posterior, depois do deploy da rota nova.

- Texto livre de erro (banco, rede ou Asaas) pode conter dado pessoal: nunca vai para log nem para a resposta; só códigos estruturados ou de lista fechada (`src/lib/safe-log-codes.ts`; formato de token não é confiança). Ação que move dinheiro real a partir do painel admin exige o mesmo gate das páginas `/admin` (aal2), não só o papel. (2026-11-06, local.)

## Estado técnico observado

- Checkout de integração: `D:/Projetos/_recovery/nauticflow-asaas-main-20261023`, main LOCAL em `58fdcc8f120b8c9fc8210019b580610de7f7c3a4` na conferência de 2026-11-25, antes desta edição documental. `07d7e70` foi o destino do fast-forward autorizado de 21 commits desde `66553f9`; `58fdcc8` é o commit documental posterior, sem alteração do executável validado. Não houve push, deploy ou SQL remoto nesta integração/validação local.
- Worktree original: `D:/Projetos/Nauticflow`, branch `recovery/asaas-wip-20261023-173039`. Na integração estava em `cde4f8d`; depois foi observada em `d9da98763f5b58d1827efea0390f455bfcbf6a57`, status limpo. O usuário confirmou ser responsável pelo commit e push dessa branch; o reflog local registra commit em 2026-11-24 às 11:35:17 e `update by push` às 11:35:22 (-03:00), sem consulta remota nesta conferência. O commit adiciona somente `.serena/.gitignore` e `.serena/project.yml`; conteúdo não aberto, sem alterações em código da aplicação ou migrations nesse commit. São agora três commits exclusivos da branch WIP contra main, incluindo os dois snapshots anteriores; nenhum deles foi integrado nesta etapa. Preservar sem limpeza automática e não confundir localização canônica com branch aberta em cada worktree.
- `package.json` confirma Next.js 16.3.x, React 19.1.x, Supabase, TypeScript e Tailwind; README/documentação antiga ainda citam Next 14/React 18 em partes.
- O inventário de alterações não commitadas da análise inicial é histórico. Os sete arquivos da correção final da 0091 foram commitados em `07d7e70` e a sincronização documental anterior em `58fdcc8`. A atualização de 2026-11-25 está autorizada somente para `TASKS.md`, este arquivo e `supabase/tests/README.md`, sem commit, alteração de código, SQL ou publicação; não confundir autorização documental com autorização de execução.
- A API pública tem contrato próprio em `docs/PUBLIC-API-CONTRACT.md`, incluindo campos, paginação, URLs assinadas, erros e timezone UTC.
- Kong (2026-11-04): só o ensaio reduzido P2 real4 (Kong real + upstream fictício, sem Next, PostgREST ou banco) foi comprovado, com PASS dentro do escopo e das medições do harness. A P2 integrada não foi executada e o aceite integral da P1 continua pendente (encaminhamento IPv4). Detalhes e ressalvas em `supabase/tests/README.md`.

## Marco local e limites de publicação

- Validação executável de `58fdcc8`: em 2026-11-24, Vitest 18 arquivos/410 testes, TypeScript sem erros, ESLint zero erros/quatro avisos `<img>` e harness simulado 233/233. Em 2026-11-25, build isolado PASS (exit 0), 244 fontes conferidas e rota do webhook presente no artefato; dependências locais reutilizadas, saída restrita a Google Fonts. Os 36 diagnósticos `DYNAMIC_SERVER_USAGE` não impediram o build, que classificou as rotas afetadas como dinâmicas; não é teste funcional/HTTP.
- Banco novo b (2026-11-24): cadeia disponível com 85 arquivos SQL selecionados, incluindo instalação integral de 0090–0092; pgTAP 63/63, 19/19 e 27/27. Grants de plataforma/pgTAP/auditoria auxiliares somente no laboratório, fixtures verificadas revertidas, shutdown limpo, sem portas ou rede externa; não é clone fiel de Production. Tentativa a de bootstrap e coleta inicial reprovada por NOTICE preservadas. Fontes, limites e evidências em `supabase/tests/README.md`.
- 0091: serialização por chave global antes do replay e comparação de empresa/reserva/motivo/override. O PASS concorrente real `e1,e2` é da rodada anterior sobre dump estrutural, não foi repetido no banco novo b. A última rodada sequencial não comprova novas corridas nem muda a ressalva de shutdown do laboratório antigo; `d1,d2` reais da 0092 continuam pendentes.
- 0090: política `100/3600` aceita somente como planejamento. Davi é o responsável pelo plano inicial de conferência diária em planilha privada, sem ações financeiras; acompanhamento ainda não configurado. Falhas de captura podem continuar sem identificação do evento.
- Migrations 0083–0088 continuam ausentes e não foram recriadas; isso não demonstra automaticamente dependência das três migrations ensaiadas. A validação local acima não fecha equivalência remota, P1/P2 integrada, revisão de integração/segurança, operação da 0090 ou tratamento da 0092 na publicação. Definir sequência banco/aplicação e revalidar gatilhos antes de qualquer push; nenhuma integração local ou PASS autoriza produção.
- Na conferência final do build, os sete containers novos estavam encerrados com exit 0, sem OOM; recursos preexistentes preservados por comparação de identidade/estado/mounts/rede e ambas as worktrees limpas. A edição documental seguinte não reinicia recursos nem repete testes. Evidências locais em cache não são backup permanente.
- AI Brain não foi consultado nem atualizado nesta edição documental: autorização limitada aos três documentos locais, sem acesso remoto.

## Não registrar

Não salvar tokens, chaves do Asaas/Supabase, senhas, dados pessoais de operadores/clientes ou dumps de produção.
