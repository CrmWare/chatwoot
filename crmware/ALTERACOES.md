# Alterações do fork CrmWare ao Chatwoot

Cada alteração vive num ramo `crmware/<tag>-…` a partir da tag oficial, com a sua spec em `spec/crmware/`.
Para passar a uma tag nova: `git switch -c crmware/<tag-nova>-i3m <tag-nova>`, `git cherry-pick` dos commits indicados, resolver, e correr a spec indicada e as specs dos ficheiros tocados.

## v4.20.1 — Logs sem conteúdo nem identificadores das pessoas (i3m #62, aprovado por Manuel a 16-dez)

- **Ramo:** `crmware/v4.20.1-i3m` (a partir de `v4.20.1`, `b2f94636d3`).
- **Commits (por esta ordem):**
  1. `02ee3f2e62` `fix(logs): no message content or contact identifiers in logs (i3m #62)`
  2. `d7daad18f9` `fix(logs): no job arguments or exception messages in Sidekiq, Active Job and Sentry error reports (i3m #62)`
  3. `1ee943955b` `fix(logs): redact exception messages on Active Job retry, retry-stopped and discard lines (i3m #62)`
- **Porquê:** o Chatwoot regista, ao nível `info`, o texto das mensagens, os telefones, IGSID e emails, os campos do pré-chat, os corpos das respostas da Meta, os argumentos dos jobs e as mensagens das exceções. O `DETAIL` do Postgres traz os valores. Cada linha passa a levar só a classe, ids internos e códigos de erro.
- **Ficheiros alterados:**
  - Inicializadores:
    - `config/initializers/active_job_log_arguments.rb` (novo): `log_arguments = false` em todo o Active Job, incluindo o `MailDeliveryJob`. As linhas de erro, repetição e descarte do Active Job ficam sem a mensagem da exceção (redação de `payload[:exception_object]` e `payload[:error]`).
    - `config/initializers/sidekiq.rb`: o handler de erros por omissão do Sidekiq, que registava o job hash e a mensagem, é substituído por `ChatwootRedactedErrorHandler` (contexto, classe, jid, job_id e classe da exceção). O handler do `sentry-sidekiq` mantém-se.
    - `config/initializers/sentry.rb`: `SentryJobScrubber` em `before_send` e `before_send_transaction`. Sem os argumentos dos jobs no contexto `sidekiq` e no `extra` do Active Job.
    - `config/initializers/filter_parameter_logging.rb`: + `content text body message messages messaging entry changes caption name email phone_number from wa_id custom_attributes`.
  - Jobs: `app/jobs/application_job.rb` (`discard_on` sem argumentos), `app/jobs/mutex_application_job.rb` (sem a chave do bloqueio no log e na exceção, sem hash), `app/jobs/agent_bots/webhook_job.rb`, `app/jobs/webhooks/instagram_events_job.rb`.
  - Instagram: `app/services/instagram/{base_send_service,message_text,test_event_service}.rb`, `app/services/instagram/messenger/message_text.rb`.
  - WhatsApp: `app/services/whatsapp/{incoming_message_service_helpers,user_id_rotation_service}.rb`, `app/services/whatsapp/providers/base_service.rb`.
  - Outros: `app/builders/contact_inbox_builder.rb`, `app/mailers/conversation_reply_mailer.rb`.
  - Specs upstream ajustadas: `spec/services/whatsapp/user_id_rotation_service_spec.rb` (2 regex), `spec/services/whatsapp/providers/whatsapp_cloud_service_spec.rb` (`code:` em 2 doubles).
- **Spec:** `spec/crmware/logs_sem_conteudo_spec.rb`, com 24 exemplos:
  - request-level, com captura de `Rails.logger`, Active Job, Action Mailer, Action Controller e do logger do Sidekiq ao nível `info`;
  - marcadores fictícios `ZQX…` e o telefone `351912000555`.
- **Reaplicar:**
  1. `git cherry-pick 02ee3f2e62 d7daad18f9 1ee943955b` sobre a tag nova.
  2. Correr a spec e também `spec/jobs/`, `spec/services/instagram/`, `spec/services/whatsapp/`, `spec/mailers/conversation_reply_mailer_spec.rb`, `spec/builders/contact_inbox_builder_spec.rb` e `spec/controllers/webhooks/`.
  3. Na tag nova, confirmar:
     - que o `ActiveJob::LogSubscriber` ainda lê a exceção de `payload[:exception_object]` ou de `payload[:error]`;
     - que o `Sidekiq::Config::ERROR_HANDLER` ainda existe;
     - se há logs novos, com `grep -rn "Rails.logger" app/services/{whatsapp,instagram} app/jobs app/builders app/mailers`.
- **Implantação (obrigatório, fora do código):**
  - `LOG_LEVEL=info` (é o valor por omissão). Ao nível `debug`, o SQL, o ActionCable e o corpo dos emails voltam ao log.
  - `DISABLE_GRAVATAR` ligado na configuração da instalação. Sem ele, o Gravatar recebe o MD5 do email do contacto. Sem ele, uma resposta 404 do Gravatar também regista esse MD5 ao nível `info`.
  - `SENTRY_DSN` por definir. Se for definido, acrescentar `DISABLE_SENTRY_PII=true`: o scrubber tira os argumentos dos jobs, mas o Sentry continua a receber as mensagens das exceções e, com PII, os corpos dos pedidos (os webhooks).
- **Fora do âmbito (conhecido, não usado pelo i3m):** campanhas do WhatsApp (`oneoff_campaign_service.rb` regista nome e telefone), Captain (`chat_helper` e transcrição de áudio, desligada na conta do i3m), chamadas do WhatsApp, erros da leitura de stories do Instagram e emails de agentes em `application_mailer`.
- **Ambiente de teste:**
  - contentor `ruby:3.4.13` com a worktree em `/app`, e Postgres e Redis do `docker-compose.yaml` de desenvolvimento;
  - `GRPC_RUBY_BUILD_PROCS=2 bundle install` e `nodejs`;
  - sem `.env` na worktree.

## v4.20.1 — Imagem EE própria no GHCR (i3m #62)

- **Commits (no mesmo ramo, depois dos três acima):**
  1. `e5c1d35260` `ci(crmware): build and publish the EE image on crmware-* tags (i3m #62)`
  2. `d5a09ddaaf` `ci(crmware): do not persist the checkout token; make the shape test exact (i3m #62)`
  3. `69cc926de8` `ci(crmware): pin job and step settings in the shape test, add the mutation run (i3m #62)`
- **Workflow:** `.github/workflows/crmware-i3m-imagem.yml`. Corre só com o push de uma tag `crmware-*` (só o admin as cria). Permissões `packages: write` e `contents: read`, actions fixadas por SHA, checkout sem credenciais persistidas, `runs-on: ubuntu-latest`. Constrói `docker/Dockerfile` com `ENV CW_EDITION="ee"` para `linux/amd64` e publica `ghcr.io/crmware/chatwoot:<tag>` (pacote privado) com o `GITHUB_TOKEN`. O digest fica no resumo do job.
- **Testes:** `spec/crmware/workflow_shape_test.sh` (forma exata, com `yq`) e `spec/crmware/workflow_mutations.sh` (28 mutações, todas detetadas); `actionlint` limpo.
- **Reaplicar:** `git cherry-pick e5c1d35260 d5a09ddaaf 69cc926de8` e correr os dois scripts e o `actionlint`.
- **Depois da primeira publicação:** confirmar que o pacote é privado (`gh api orgs/CrmWare/packages/container/chatwoot --jq .visibility`).

## v4.20.1 — Comentários do Instagram com destino explícito, respostas privadas e estado do comentário (i3m #73)

- **Ramo:** `crmware/comentarios-i3m`, a partir de `crmware/v4.20.1-i3m` (`69cc926de8`); o `crmware/v4.20.1-i3m` avançou para `3cc959bf0a` e a imagem é a tag `crmware-v4.20.1-i3m.2`.
- **Base:** o PR upstream chatwoot/chatwoot#14791 (gestão de comentários de posts e reels), nos commits `768789a024`..`1e55d16d33` e no `16e6f77692` (#16851, citação externa entre conversas), seguidos dos commits do i3m.
- **Commits do i3m (por esta ordem):**
  1. `6f9ed75314` `feat(instagram): comments with explicit destination, private replies and comment state (i3m #73)`
  2. `c54b5e9bfd` `fix(instagram): never resend a comment reply that may have reached Meta (i3m #73)`
  3. `e438791b99` `fix(instagram): retry Meta's transient errors 1 and 2 on comment replies (i3m #73)`
  4. `3cc959bf0a` `fix(instagram): lock the claim row and retry errors raised before the POST (i3m #73)`
- **Porquê:** o i3m responde a comentários com uma resposta privada (uma por comentário, até 7 dias) e uma resposta pública curta, escolhendo o destino de forma explícita. O Chatwoot não pode reenviar uma resposta que possa já ter chegado à Meta.
- **Ficheiros principais:**
  - `app/services/instagram/comment_reply_service.rb` (envio da resposta pública ou privada, com reclamação prévia), `comment_state.rb`, `comment_text.rb`, `send_on_instagram_service.rb`;
  - modelos e tabelas `crmware_instagram_private_replies` e `crmware_instagram_public_replies` (`app/models/crmware_instagram_{private,public}_reply.rb`, migração `db/migrate/20261218100000_create_crmware_instagram_private_replies.rb`), com chave única por comentário;
  - `app/jobs/webhooks/instagram_events_job.rb`, `app/models/channel/instagram.rb`, `app/models/conversation.rb`, `app/controllers/webhooks/instagram_controller.rb`;
  - `config/installation_config.yml`: `ENABLE_INSTAGRAM_CHANNEL_COMMENTS` (desligada por omissão);
  - `lib/tasks/instagram_comments.rake`: `instagram:resubscribe_comments[INBOX_ID]` e `instagram:unsubscribe_comments[INBOX_ID]` (só o campo `comments`, mantendo as mensagens).
- **Regras do i3m no envio:** os códigos 1 e 2 da Meta repetem-se só quando está provado que a resposta não foi aceite; um comentário só conta como apagado depois de duas respostas 100/33 e de uma leitura de controlo; erros antes do POST repetem-se com a linha de reclamação bloqueada.
- **Spec:** `spec/crmware/comentarios_spec.rb` e `spec/crmware/comentarios_commit_spec.rb` (os commits acima, por esta ordem), mais as specs dos ficheiros tocados (`spec/services/instagram/`, `spec/models/channel/instagram_spec.rb`, `spec/controllers/webhooks/instagram_controller_spec.rb`, `spec/lib/tasks/rake/task_instagram_comments_spec.rb`). A `spec/crmware/logs_sem_conteudo_spec.rb` continua verde.
- **Reaplicar:** sobre o ramo i3m da tag nova, `git cherry-pick` de `768789a024`..`1e55d16d33`, `16e6f77692` (se o upstream ainda não os tiver) e dos quatro commits do i3m; correr as specs acima.
- **Implantação (ordem obrigatória):** imagem nova com `ENABLE_INSTAGRAM_CHANNEL_COMMENTS` desligada e `db:migrate`; depois o BDR do i3m com as migrações 048–056; só então ligar a configuração no Super Admin e correr `instagram:resubscribe_comments` para a caixa. Nunca subscrever `comments` numa conta antes de esta imagem estar no ar (a v4.20.1 original falha no evento de teste, upstream #15494). Reversão: `instagram:unsubscribe_comments` e desligar a configuração.
