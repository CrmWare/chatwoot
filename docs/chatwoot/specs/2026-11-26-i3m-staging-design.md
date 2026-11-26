# Chatwoot de avaliação em `platform.staging.i3m.pt` (servidor de staging LeiUtils)

Estado: **aprovado (opção E), sob as condições de arranque abaixo**. Data: 2026-11-26. Voltar ao [índice](../README.md).

## Intenção

Avaliação interna do Chatwoot, descartável, com canais reais da Meta (WhatsApp Cloud API e Instagram) em modo de desenvolvimento. Não serve clientes nem dados de produção.

- **Objetivo:** Chatwoot `v4.20.1` acessível em `https://platform.staging.i3m.pt`, com inboxes WhatsApp e Instagram a receber e a enviar mensagens de contas de teste.
- **Não-objetivos:** alta disponibilidade, backups, email transacional fiável, funcionalidades pagas (Captain etc.).
- **Anti-objetivo:** alterar a leiutils-app ou deixar o staging da LeiUtils num estado que não volte com um `start`.

## Janela

**2026-11-26 → 2026-12-10 (2 semanas).** O staging da LeiUtils fica parado durante toda a janela. O Chatwoot e a LeiUtils **nunca correm ao mesmo tempo**: disputam as portas 80/443.

Estado em 2026-11-26 (declarado pelo Manuel):
- Staging da LeiUtils parado com `docker compose … stop`. A probe `ps` não mostra nenhum serviço a correr.
- Workflow `deploy-staging.yml` **desativado** (`disabled_manually`).
- #990 informado de que a prova de 2026-11-28 se perde.

## Restrições (com evidência)

- O servidor é `leiutils-staging` (138.201.117.250, Hetzner). O Caddy da LeiUtils publica 80/443 (`leiutils-app/docker/compose.prod.yml`, serviço `caddy`). Está parado, por isso as portas estão livres.
- A rede `leiutils` não está isolada e o Redis da LeiUtils não tem password. Por isso o Chatwoot **não** se liga a essa rede.
- Todos os serviços da LeiUtils têm `restart: unless-stopped` e foram parados à mão. Por isso ficam parados mesmo depois de um reboot ou de um restart do Docker.
- Regra do fork Chatwoot: só ficheiros novos, nenhum ficheiro do upstream alterado ([README](../README.md)).
- Imagem oficial, sem build próprio ([instalacao.md § 2](../instalacao.md#2-revisão-presente-no-repositório)).

## Abordagens consideradas

| | Abordagem | Decisão |
|---|---|---|
| A | Só túnel SSH (`127.0.0.1:3000`) | Rejeitada: sem URL público não há webhooks da Meta |
| B | Subdomínio pelo Caddy da LeiUtils | Rejeitada: punha um Rails exposto na rede da LeiUtils (Redis sem password, Postgres, app sem passar pelo Caddy), deixava um ficheiro fora do repositório partir os deploys e a entrada da LeiUtils, e alterava a entrada de **produção** (`compose.prod.yml`, `Caddyfile`) para uma avaliação descartável |
| C | Servidor Hetzner próprio | Rejeitada pelo Manuel |
| D | Túnel de saída (Tailscale Funnel) | Alternativa válida; perde o domínio |
| **E** | **Stack Chatwoot com Caddy próprio em 80/443 enquanto a LeiUtils está parada** | **Escolhida** |

## Desenho

1. **Stack isolada**, projeto Compose próprio `chatwoot` em `/opt/chatwoot`:
   - `caddy:2-alpine` fixado por digest, a publicar `80:80` e `443:443`, com volumes próprios `caddy_data` e `caddy_config`. Não toca nos volumes da LeiUtils.
   - `chatwoot/chatwoot:v4.20.1` fixado por digest (serviços `rails` e `sidekiq`).
   - `pgvector/pgvector:pg16` e `redis:alpine`, **ambos com password**, e volumes próprios.
   - Anexos locais (`ACTIVE_STORAGE_SERVICE=local`) num volume.
   - Uma rede própria `chatwoot`. Só o Caddy publica portas.
   - `restart: unless-stopped` em todos os serviços.
2. **Ficheiros no fork** (novos), em `crmware/deploy/i3m/`: `docker-compose.yml`, `.env.example`, `Caddyfile`.
   O `Caddyfile` tem um único site, `platform.staging.i3m.pt { reverse_proxy rails:3000 }`.
   Os segredos ficam só em `/opt/chatwoot/.env`, com `root:root 0600`, e nunca são commitados: `SECRET_KEY_BASE`, as passwords do Postgres e do Redis, e o app secret e o verify token da Meta.
3. **Configuração do Chatwoot:**
   - `FRONTEND_URL=https://platform.staging.i3m.pt`
   - `ENABLE_ACCOUNT_SIGNUP=false`
   - `RAILS_ENV=production`
   - Preparar a base de dados: `docker compose run --rm rails bundle exec rails db:chatwoot_prepare` (confirmado: condição 2)
   - Primeiro utilizador e Super Admin criados pela consola.
4. **Exclusão mútua (regra operacional):**
   - Antes de arrancar o Chatwoot, confirmar com a probe `ps` que nenhum serviço da LeiUtils está a correr (condição 3).
   - **Durante a janela não há deploys do staging da LeiUtils.** Um `deploy-staging` faria `up -d` a toda a stack, o Caddy da LeiUtils falharia a apanhar as portas 80/443, e a LeiUtils ficaria meio arrancada ao lado do Chatwoot. O workflow está desativado. Só se reativa no passo 5.3.
5. **Fim da janela (ou antes, se for preciso a LeiUtils):**
   1. `docker compose down -v` em `/opt/chatwoot`. Isto apaga também os certificados do Chatwoot. Apagar `/opt/chatwoot`.
   2. `docker compose --env-file .env -f docker/compose.prod.yml start` em `/opt/leiutils`.
   3. `gh workflow enable deploy-staging.yml`.
   4. Retomar o monitor do UptimeRobot.
   5. Confirmar: probe `ps` com todos os serviços `running`; `/up` 200; `ops:health-check` sem falhas; heartbeat do scheduler presente.
   6. Paddle sandbox: confirmar que o destino de notificações continua ativo depois de duas semanas de entregas falhadas. Decidir o #990 entre (a) e (b).
   7. Apagar o registo DNS `platform.staging.i3m.pt`, ou deixá-lo morto.

## Condições de arranque

| # | Condição | Estado |
|---|---|---|
| 1 | **DNS propagado:** `dig +short platform.staging.i3m.pt` devolve `138.201.117.250` antes de o Caddy do Chatwoot arrancar. Sem isso, a emissão do certificado falha e o Caddy entra em backoff | ✅ 2026-11-26: `dns1`/`dns2.logotipo.net`, 1.1.1.1, 8.8.8.8 e o resolver local devolvem `138.201.117.250` (TTL 300, sem AAAA). **Repetir imediatamente antes do arranque** |
| 2 | **Confirmado contra a v4.20.1 do fork:** o comando `db:chatwoot_prepare` e os caminhos `/webhooks/whatsapp/<número>` e `/webhooks/instagram` | ✅ `git show v4.20.1:lib/tasks/db_enhancements.rake` linha 17 (`task chatwoot_prepare`: sem `ar_internal_metadata` carrega o schema e corre o seed, depois migra; sem base de dados corre `db:setup`). `git show v4.20.1:config/routes.rb` linhas 754–757: `GET`/`POST 'webhooks/whatsapp/:phone_number'` e `GET`/`POST 'webhooks/instagram'` |
| 3 | **Imediatamente antes do arranque:** a probe `ps` confirma que nenhum serviço da LeiUtils está a correr | ⏳ Por fazer no momento do arranque (exige SSH) |

## Pré-requisitos (do Manuel)

- **SSH como root:** `root@138.201.117.250` com `~/.ssh/leiutils_hetzner`. A chave **não** é recusada: tem passphrase, por isso os comandos correm num terminal do Manuel, ou depois de `ssh-add -t <tempo>` nesse terminal.
- ✅ Registo DNS `A platform.staging.i3m.pt → 138.201.117.250`. A zona `i3m.pt` está em `dns1/dns2.logotipo.net`.
- Para a fase dos canais: app Meta do tipo Business, com o produto WhatsApp e um Instagram Tester.

## Consequências para a LeiUtils durante a janela (aceites)

- O staging fica em baixo duas semanas. O UptimeRobot fica em pausa.
- Os backups diários não correm. O último dump fica guardado na Hetzner com Object Lock de 30 dias, por isso continua lá quando a janela acabar.
- A prova do #990 de 2026-11-28 perde-se (registado em #990).
- Não se pode validar nenhuma alteração da LeiUtils no staging.

## Verificação

- Antes de arrancar: as condições 1 a 3. `free -h` e `df -h` medidos.
- `docker compose run --rm caddy caddy validate --config /etc/caddy/Caddyfile` passa.
- `curl -s https://platform.staging.i3m.pt/api` devolve `"version":"4.20.1"`, e `queue_services` e `data_services` a `ok`.
- `curl -sI https://staging.leiutils.pt` falha a ligar: confirma que não há uma LeiUtils meio arrancada.
- Canais: o GET de verificação da Meta aos webhooks tem sucesso. Uma mensagem de teste chega ao inbox e a resposta chega ao telemóvel.
- Fim da janela: os critérios do passo 5.5.

## Decisões deixadas a quem implementa (corrigíveis)

- SMTP: não configurar. A recuperação de password não funciona.
- Edição community: a imagem inclui `enterprise/`, mas as funcionalidades pagas ficam inativas.
- Limites de memória: não são precisos para proteger a LeiUtils, porque as duas não correm ao mesmo tempo. Ficam opcionais.
- Firewall da Hetzner: não verificada. As portas 80/443 já estavam abertas para a LeiUtils.
