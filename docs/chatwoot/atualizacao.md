# O que condiciona a próxima atualização

Voltar ao [índice](README.md).

## 1. Registo de desvios locais

Tudo o que diverge de `chatwoot/chatwoot` entra aqui. Uma linha por desvio, com a dependência exata, o porquê e o teste que deteta uma incompatibilidade.

| # | Desvio | Ficheiro(s) | Nível ([produto.md § 3](produto.md#3-interfaces-de-extensão-por-estabilidade)) | Razão | Dependência introduzida | Teste antes/depois da atualização |
|---|---|---|---|---|---|---|
| D1 | Instruções persistentes do agente com a missão, regra do fork e import do índice | `.claude/CLAUDE.md` (ficheiro novo; `.claude/` está no `.gitignore` do upstream, por isso foi adicionado com `git add -f`) | Documental, ficheiro novo | Uma sessão nova tem de descobrir a missão e esta memória a partir do repositório, sem editar o `AGENTS.md` do upstream | Nenhuma em runtime. Risco residual: conflito add/add se o upstream passar a versionar `.claude/CLAUDE.md` | Antes e depois do merge: `git ls-tree -r --name-only upstream/<alvo> -- .claude` vazio; `git ls-files .claude/CLAUDE.md` devolve o ficheiro; `git diff --name-only upstream/<alvo>...HEAD` lista só `.claude/CLAUDE.md`, `docs/chatwoot/*` e `crmware/*` |
| D2 | Base de conhecimento | `docs/chatwoot/*.md` (ficheiros novos) | Documental, ficheiro novo | Memória técnica da instalação | Nenhuma. Risco: o upstream criar `docs/chatwoot/` | `git ls-tree -r --name-only upstream/<alvo> -- docs/chatwoot` vazio |
| D3 | Ficheiros de deploy da instância de avaliação i3m ([#1](https://github.com/CrmWare/chatwoot/issues/1)) | `crmware/deploy/i3m/*` (ficheiros novos) | Configuração de deploy, ficheiro novo; usa a imagem oficial | Correr o Chatwoot em `platform.staging.i3m.pt` | Depende de `docker/entrypoints/rails.sh`, `config/sidekiq.yml` e `db:chatwoot_prepare` na imagem alvo, e das variáveis de `.env.example` do upstream | `git ls-tree -r --name-only upstream/<alvo> -- crmware` vazio; ao mudar de versão, comparar `docker-compose.production.yaml` e `.env.example` do upstream entre revisões e correr `bash crmware/deploy/i3m/check.sh` |
| D4 | Scripts de teste de comportamento da instância i3m | `crmware/tests/i3m/*.rb` (ficheiros novos) | Scripts operacionais, ficheiro novo; correm com `rails runner` no contentor | Repetir os testes de avaliação depois de cada atualização ([resultados](testes/2026-11-28-avaliacao-i3m.md)) | Interfaces internas (nível C, só para teste): modelos `User`, `AccountUser`, `Inbox`, `AgentBot`, `Conversation`, `Message`, `Contact`, `Company`, `Whatsapp::IncomingMessageWhatsappCloudService` e `Imap::DeletedMessageTracker`. Nada em runtime da aplicação | `git ls-tree -r --name-only upstream/<alvo> -- crmware` vazio; depois da atualização, correr os scripts em staging: um erro de execução indica uma interface interna alterada, e um resultado diferente indica uma mudança de comportamento |

Nenhum ficheiro versionado pelo upstream está alterado e não há desvios de código em 2026-11-26 (ver [instalacao.md § 2](instalacao.md#2-revisão-presente-no-repositório)). Teste global: `git diff --name-only --diff-filter=M upstream/develop...HEAD` tem de sair vazio (nenhum ficheiro do upstream modificado).

## 2. Registo de decisões

| Data | Decisão | Razão | Alternativas rejeitadas | Estado |
|---|---|---|---|---|
| 2026-11-26 | O fork só acrescenta ficheiros novos; nunca edita ficheiros versionados pelo upstream | Pedido da equipa: alterar o nosso repositório sem criar problemas de upgrade | Bloco no `AGENTS.md` (rejeitado: altera ficheiro do upstream e gera conflitos) | Decidido pela equipa |
| 2026-11-26 | Memória em `docs/chatwoot/`; instruções persistentes em `.claude/CLAUDE.md`, que importa o índice | Ficheiros novos em caminhos que o upstream não usa; o Claude Code carrega `.claude/CLAUDE.md` em cada sessão | `CLAUDE.local.md` (ignorado pelo git, não partilhado); repositório separado (memória longe do código que descreve) | Proposta — aguarda aprovação |
| — | Seguir `develop` vs uma tag de release do upstream | Ver questão Q4 | — | **Em aberto** |

## 3. Procedimento de atualização

### Antes

1. Registar a versão e o Git SHA em produção ([instalacao.md § 3](instalacao.md#3-versão-efetivamente-em-produção-)).
2. `git fetch upstream --tags` e escolher o alvo (tag de release ou commit de `develop`, conforme a decisão Q4).
3. Ler as notas de versão de **todas** as releases entre a versão atual e o alvo: https://github.com/chatwoot/chatwoot/releases. Assinalar alterações a runtime (ex.: `v4.20.1` exige Ruby 3.4.13 em instalações não-Docker), migrações pesadas, funcionalidades descontinuadas e alterações a APIs/webhooks.
4. Para cada desvio em § 1, correr o teste "antes" e confirmar que passa.
5. Para cada integração externa que dependa das interfaces nível A (webhooks, APIs, agent bots, dashboard apps), comparar a interface entre revisões:
   ```bash
   git diff <atual>..<alvo> -- swagger/ app/models/webhook.rb app/listeners/webhook_listener.rb \
     app/listeners/agent_bot_listener.rb app/models/dashboard_app.rb app/javascript/sdk/
   ```

### Durante

6. Merge do upstream num branch próprio; resolver conflitos apenas em ficheiros listados em § 1. Um conflito noutro ficheiro indica um desvio não registado — parar e registá-lo.
7. `git log --oneline upstream/<alvo>..HEAD` deve listar apenas os commits dos desvios registados.

### Depois

8. Correr os testes de cada desvio (§ 1) e os testes de contrato das integrações (Q5). Em staging, correr também os scripts de `crmware/tests/i3m/` e comparar com os resultados registados em [testes/2026-11-28-avaliacao-i3m.md](testes/2026-11-28-avaliacao-i3m.md) (o `q5_email_portal.rb` envia um email real).
9. Em staging: `curl -s https://<host>/api` devolve a versão alvo; Super Admin → Instance Status com migrações `completed`.
10. Atualizar [instalacao.md](instalacao.md) (SHA, versão, data) e o SHA de referência em [produto.md](produto.md).

## 4. Questões em aberto

| # | Questão | Porque importa | Verificação necessária | Dono |
|---|---|---|---|---|
| Q1 | Que versão e que Git SHA correm em produção? | Sem isto não há base para comparar nem para planear a atualização | `curl -s https://<host>/api` (campo `version`) e Super Admin → Instance Status (*Git SHA*) | Equipa |
| Q2 | Que edição e plano estão efetivamente ativos? | Determina se as funcionalidades Enterprise/premium estão disponíveis por configuração antes de se desenvolver | Super Admin → Instance Status (*Chatwoot edition*); `rails runner` em [instalacao.md § 4](instalacao.md#4-edição-) | Equipa |
| Q3 | Modelo de instalação (Docker/systemd/PaaS), versões de PostgreSQL e Redis, armazenamento, email | Condiciona o procedimento de atualização e requisitos de runtime | Inventário do ambiente; registar em [instalacao.md § 5](instalacao.md#5-modelo-de-instalação-) | Equipa |
| Q4 | Política de referência: seguir `upstream/develop` (atual) ou fixar em tags de release? | `develop` traz commits não lançados (51 à frente de `v4.20.1`); as releases são o ponto suportado | Decisão da equipa; registar em § 2 | Equipa |
| Q5 | Que integrações externas usam webhooks/APIs/agent bots/dashboard apps, e que testes de contrato existem? | São o que pode partir silenciosamente numa atualização | Levantamento em [instalacao.md § 6](instalacao.md#6-integrações-e-configuração-); definir um teste por integração | Equipa |
| Q6 | Codex e Windsurf não descobrem esta memória: o Codex só lê `AGENTS.md` (do upstream) e o Windsurf lê `.windsurf/rules/` (do upstream) | Sessões nessas ferramentas não carregam a missão | Opções sem editar ficheiros do upstream: criar `.windsurf/rules/crmware.md` (ficheiro novo); no Codex, configuração local (`~/.codex/AGENTS.md`) ou indicar o índice no prompt. Decidir e registar como desvio | Equipa |
| Q7 | Para que serve o branch `produto` face a `develop`? | Hoje são idênticos; convém saber qual é o branch de deploy | Decisão da equipa; registar em § 2 | Equipa |
