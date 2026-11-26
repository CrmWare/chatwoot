# O que temos instalado

Estado registado em **2026-11-26**. Voltar ao [índice](README.md).

Legenda: ✅ verificado com evidência local · ❓ por verificar (ver [questões em aberto](atualizacao.md#4-questões-em-aberto)).

## 1. Repositórios

| Remote | URL | Papel |
|---|---|---|
| `origin` | `https://github.com/CrmWare/chatwoot.git` | Fork da CrmWare. Branches `develop` (default) e `produto` |
| `upstream` | `https://github.com/chatwoot/chatwoot.git` | Repositório oficial |

Evidência ✅: `git remote -v`; `git branch -a`.

## 2. Revisão presente no repositório

| Facto | Valor | Evidência |
|---|---|---|
| Commit de `produto` | `73df3a6103` — "perf: stop hidden dashboard tabs from refetching conversation counts (#16832)", 2026-11-26 | ✅ `git log -1 produto` |
| Relação com o upstream | `produto` = `origin/develop` = `upstream/develop` (0 commits de diferença em qualquer sentido) | ✅ `git rev-list --left-right --count upstream/develop...produto` → `0 0` |
| Versão declarada | `4.20.1` | ✅ `config/app.yml` (`version: '4.20.1'`) |
| Release mais próxima | `v4.20.1`. A tag está num merge commit em `upstream/master` (`b2f94636d3`); a sua árvore é idêntica a `bdd343d9b5` "Bump version to 4.20.1" em `develop` | ✅ `git diff --quiet bdd343d9b5 v4.20.1 && echo identical` → `identical` |
| Distância à release | `produto` está **51 commits upstream não lançados** à frente de `v4.20.1` | ✅ `git log --oneline bdd343d9b5..produto \| wc -l` → `51` |
| Commits próprios da CrmWare | Nenhum | ✅ contagem `0 0` acima |

**Referência upstream para comparar alterações:** `upstream/develop @ 73df3a6103` (código exato) e `v4.20.1` (última release contida). Para recalcular depois de um fetch:

```bash
git fetch upstream --tags
git rev-list --left-right --count upstream/develop...produto   # <só upstream> <só nosso>
git log --oneline upstream/develop..produto                     # commits só nossos (desvios)
grep version config/app.yml                                     # versão declarada
# release contida: procurar o commit "Bump version to X" em develop
git log --oneline --grep='^Bump version to' -1 produto
```

> ⚠️ `git describe --tags` devolve `v4.11.2` e **é enganador**: as tags de release do Chatwoot estão em merges para `master`, não em `develop`. Usar o método acima.

## 3. Versão efetivamente em produção ❓

Desconhecida. O repositório não contém a configuração do ambiente de produção (o `docker-compose.production.yaml` é o exemplo upstream com `chatwoot/chatwoot:latest`).

Verificação (qualquer uma serve; registar aqui o resultado com data):

- `curl -s https://<host-produção>/api` → campo `version` (`app/controllers/api_controller.rb`, rota pública `get '/api'`).
- Super Admin → **Instance Status**: mostra *Chatwoot version*, *Git SHA*, *Chatwoot edition* e estado das migrações (`app/controllers/super_admin/instance_statuses_controller.rb`).
- Se for Docker: tag/digest da imagem em execução (`docker inspect`).

O *Git SHA* do Instance Status é o dado mais preciso: permite saber se produção corre uma release ou um commit de `develop`.

## 4. Edição ❓

O código inclui `enterprise/`, por isso a edição efetiva depende do runtime:

| Condição | Edição |
|---|---|
| `DISABLE_ENTERPRISE` definido | Community |
| `enterprise/` presente, plano `community` | Enterprise code, funcionalidades pagas inativas |
| Plano `premium`/`enterprise` (`INSTALLATION_PRICING_PLAN`, `ChatwootHub.pricing_plan`) | Funcionalidades pagas ativas (`ChatwootApp.self_hosted_paid?`) |

Verificação: Super Admin → Instance Status (*Chatwoot edition*) e Super Admin → Settings (plano); ou `bundle exec rails runner 'p ChatwootApp.enterprise?, ChatwootApp.self_hosted_paid?, ChatwootHub.pricing_plan'` em produção.

## 5. Modelo de instalação ❓

Por confirmar: Docker (imagem oficial ou construída a partir deste fork via `docker/dockerfiles/rails.Dockerfile`), Linux com systemd (`deployment/`), ou PaaS. Registar host, orquestração, PostgreSQL (versão; a compose de exemplo usa `pgvector/pgvector:pg16`), Redis, armazenamento de anexos e fornecedor de email.

## 6. Integrações e configuração ❓

Vivem na base de dados de produção, não no repositório. Por levantar, por conta:

- Feature flags ativas (`Account#feature_flags`; catálogo em `config/features.yml`).
- Integrações ativas (`Integrations::Hook`; catálogo em `config/integration/apps.yml`).
- Webhooks, agent bots, dashboard apps e tokens de Platform App existentes.
- Canais/inboxes em uso.

Verificação sugerida (só leitura, em produção):

```bash
bundle exec rails runner '
Account.find_each do |a|
  puts [a.id, a.name, a.enabled_features.keys.join(","),
        a.hooks.pluck(:app_id).uniq.join(","), a.webhooks.count,
        a.inboxes.pluck(:channel_type).tally].inspect
end'
```

Confirmar os nomes dos métodos na revisão em produção antes de correr.

## 7. Personalizações locais

Nenhuma no código (ver § 2). A única alteração local é documental — ver [registo de desvios](atualizacao.md#1-registo-de-desvios-locais).
