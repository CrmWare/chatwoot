# Testes de avaliação na instância i3m (2026-11-27/28)

Instância: `platform.staging.i3m.pt` (`chatwoot/chatwoot:v4.20.1`, conta `i3m`, id 3). Referência de código: `chatwoot/chatwoot` @ [`73df3a6103`](https://github.com/chatwoot/chatwoot/tree/73df3a610359a4c12e754ac254f98d36bafe6d09); os caminhos são relativos à raiz nessa revisão.

Scripts: [`crmware/tests/i3m/`](../../../crmware/tests/i3m/). Todos criam dados marcados com `zz…` e apagam-nos no fim. Para correr:

```bash
scp crmware/tests/i3m/<script>.rb leiutils-staging:/tmp/
ssh leiutils-staging 'cd /opt/chatwoot && docker compose cp /tmp/<script>.rb rails:/tmp/<script>.rb \
  && docker compose exec -T rails bundle exec rails runner /tmp/<script>.rb </dev/null'
```

Repetir os testes depois de cada atualização; um resultado diferente dos registados abaixo é uma alteração de comportamento a rever.

Voltar ao [índice](../README.md).

## 1. Isolamento de agentes na mesma conta

Teste: [`isolamento_agentes.rb`](../../../crmware/tests/i3m/isolamento_agentes.rb), corrido a 2026-11-28 08:31 UTC e repetido às 18:02 UTC com o mesmo resultado. Dois agentes (papel `agent`), cada um membro de uma inbox API; contacto, conversa e nota na inbox A. Chamadas HTTP reais à Application API com o token de cada agente.

| Teste | Agente A (controlo) | Agente B | Código |
|---|---|---|---|
| Contacto na lista de Contactos | visível | **visível** | `app/controllers/api/v1/accounts/contacts_controller.rb:128`; `ContactPolicy` devolve `true` |
| Contacto na pesquisa de contactos | visível | **visível** | `app/services/search_service.rb:166-170` |
| Conversa em «Todas» | visível | não visível | `app/finders/conversation_finder.rb:74-94`, `app/models/user.rb:164-165` |
| Conversa/mensagem na pesquisa global | visível | não visível | `app/services/search_service.rb:34,111` |
| Conversa e mensagens por link direto | HTTP 200 | **HTTP 401** | `app/policies/conversation_policy.rb:10-30` |
| Conversas na ficha do contacto | visível | não visível | `app/controllers/api/v1/accounts/contacts/conversations_controller.rb:16-28` |
| Notas do contacto | visível | **visível** | `notes_controller` sem verificação por inbox |

**Conclusão:** as conversas estão isoladas por inbox; os contactos e as notas de contacto são partilhados por toda a conta, e qualquer agente pode editar um contacto (`ContactPolicy#update?`). Exceções que dão acesso a uma conversa: ser membro da equipa (team) da conversa, ou ser administrador. Não testado: canal Instagram real (as regras não dependem do canal), equipas, custom roles, eventos em tempo real.

## 2. Q2 — Devolução ao bot

Teste: [`q2_q3_bot_e_notas.rb`](../../../crmware/tests/i3m/q2_q3_bot_e_notas.rb), corrido a 2026-11-28 11:03 UTC e repetido às 18:03 UTC com o mesmo resultado. Inbox API com agent bot ativo; o bot aponta para um endereço `.invalid` e o payload enviado lê-se nos logs (`Enqueued AgentBots::WebhookJob`).

| Passo | Resultado |
|---|---|
| Conversa nova numa inbox com bot | `pending`, entregue ao bot (`app/models/conversation.rb:319-325`) |
| Bot passa ao humano (`toggle_status` `open` com token do bot) | `open`, sem responsável (`bot_handoff!`, `conversation.rb:189-198`) |
| Consultor atribui a si | `open`, responsável = consultor |
| Consultor «Marcar como pendente» | `pending`, **o consultor continua responsável**; o bot recebe `conversation_status_changed` e `conversation_updated` |
| Lead escreve com a conversa pendente | o bot recebe a mensagem; **o consultor recebe a notificação `assigned_conversation_new_message`** |

**Conclusão:** não há botão «Devolver ao agente»; o mais próximo é «Marcar como pendente». O bot é avisado, mas há uma notificação lateral, porque o consultor continua atribuído. Para uma devolução limpa é preciso pôr a conversa pendente **e** retirar o responsável, o que a interface não faz num passo (automação ou API). Nenhum email gerado no teste (o staging não tem SMTP).

O bot recebe todos os eventos, seja qual for o estado (`app/listeners/agent_bot_listener.rb:36-52`); retomar só em `pending` é lógica do bot.

**Comportamento a conhecer:** se a entrega de `message_created`/`message_updated` ao bot falhar com a conversa `pending`, o Chatwoot passa-a a `open` e regista *"Conversation was marked open by system due to an error with the agent bot"* (`lib/webhooks/trigger.rb:65-91`). Aconteceu no teste por causa do endereço `.invalid`. Desliga-se por conta com `keep_pending_on_bot_failure`. Os erros 429 e 500 são repetidos antes de contar como falha (`trigger.rb:3,125-127`).

**Restrição de rede:** o Chatwoot recusa webhooks para endereços de rede privada, salvo `SAFE_FETCH_ALLOW_PRIVATE_NETWORK=true` (`lib/safe_fetch.rb:36-37`). O serviço do bot tem de ter um endereço público.

## 3. Q3 — Rascunho como nota privada

Mesmo teste e execução da § 2.

| Ação | Token | Resultado |
|---|---|---|
| Criar nota privada | bot | HTTP 200; o bot recebe-a de volta em `message_created` com `private: true` (`app/models/concerns/message_filter_helpers.rb:8`) |
| Apagar a nota | bot | **HTTP 401**: os bots só podem criar mensagens (`app/controllers/concerns/access_token_auth_helper.rb:2-7`) |
| Publicar a mensagem aprovada | bot | HTTP 200; enviada ao lead com remetente `agent_bot` |
| Apagar a nota | utilizador | HTTP 200; o texto passa a "This message was deleted" e a nota fica no histórico (`messages_controller.rb:21-28`) |

**Conclusão:** o Chatwoot não aceita ações sobre a nota: não tem botões, a API não edita o texto (o `update` só muda o estado, `messages_controller.rb:16-19`) e não há forma de promover a nota a mensagem. A aprovação passa para um botão no painel do serviço: publicar uma mensagem nova (token do bot) e, se for preciso limpar o rascunho, apagar a nota com um token de utilizador. O painel pode aparecer dentro da conversa como *Dashboard App* (interface de nível A, [produto.md § 3](../produto.md#nível-a--interfaces-públicas-documentadas)); este caminho não foi testado.

## 4. Q4 — Referência do anúncio

Teste: [`q4_referencia_anuncio.rb`](../../../crmware/tests/i3m/q4_referencia_anuncio.rb), corrido a 2026-11-28 11:05 UTC na inbox WhatsApp Cloud (id 3). Webhook no formato documentado pela Meta para mensagens vindas de anúncios Click-to-WhatsApp, injetado em `Whatsapp::IncomingMessageWhatsappCloudService`.

- **WhatsApp:** o objeto `referral` fica completo em `content_attributes.referral` da mensagem: `ctwa_clid` (igual ao enviado), `source_id`, `source_url`, `source_type`, `headline`, `body`, `media_type`, `image_url` (`app/services/whatsapp/incoming_message_base_service.rb:182-183`, `incoming_message_service_helpers.rb:93-97`). Vai no payload de webhooks e do agent bot. **Não** é copiado para os atributos da conversa nem do contacto: quem precisar dele tem de o guardar ao recebê-lo.
- **Instagram:** a referência perde-se. O Chatwoot só trata os eventos `message`, `read` e `postback` (`app/jobs/webhooks/instagram_events_job.rb:14`), e a mensagem gravada só guarda `in_reply_to_external_id` (`app/builders/messages/instagram/base_message_builder.rb:164-167`). Conclusão só pelo código: injetar exigia criar um contacto Instagram, o que chama a Graph API.
- **Não testado:** um anúncio real em qualquer dos canais.

## 5. Q5 — Email de portal

Teste: [`q5_email_portal.rb`](../../../crmware/tests/i3m/q5_email_portal.rb), corrido a 2026-11-28 11:06 UTC. Email em formato de portal, enviado da caixa de leads (Gmail) para ela própria, com o lead em `Reply-To` e os dados no corpo.

- **Via:** IMAP (`imap.googlemail.com`). A entrada por domínio está desligada no staging (§ 6).
- **Tempo até à conversa:** 80 s (enviado 11:06:04, conversa 11:07:24). O Chatwoot verifica a caixa a cada minuto (`config/schedule.yml:42-45`); esperar 1–2 min.
- **Contacto:** o lead (nome e email do `Reply-To`), porque o Chatwoot usa `Reply-To` antes de `From` (`app/presenters/mail_presenter.rb:127-141`). Um portal que não ponha o lead em `Reply-To` cria o contacto com o endereço do portal.
- **Apagar não basta:** a pesquisa IMAP pede os emails desde ontem (`app/services/imap/base_fetch_email_service.rb:159-162`) e só ignora os que já têm mensagem ou estão marcados como apagados (`:42`). Essa marca (Redis, 2 dias) só é feita por `Conversations::DeleteService` (`app/services/conversations/delete_service.rb:11-15`), o caminho do botão «Apagar conversa». Uma conversa apagada de outra forma volta a ser criada no minuto seguinte. Aconteceu duas vezes neste teste até o script passar a marcar as mensagens antes de apagar.
- **Não testado:** emails reais de cada portal (Idealista, Imovirtual…). É uma só medição.

## 6. Configuração de email na instância (2026-11-27)

| Facto | Evidência |
|---|---|
| Caixa Gmail gratuita ligada por IMAP/SMTP com *app password* (exige verificação em 2 passos na conta Google) | Inbox 6 (`Channel::Email` id 2): login IMAP e SMTP aceites a partir do staging |
| IMAP em `imap.googlemail.com:993` (SSL), não `imap.gmail.com` | Com `imap.gmail.com`, o Chatwoot trata a inbox como Google OAuth antiga (`app/models/channel/email.rb:72-74`) e a API devolve sempre `reauthorization_required` sem `provider_config` (`app/views/api/v1/models/_inbox.json.jbuilder:113-114`). Resultado: banner «inbox disconnected» falso, cujo botão abre o login Google, que falha sem `GOOGLE_OAUTH_CLIENT_ID`. Os dois endereços servem o mesmo Gmail |
| SMTP em `smtp.gmail.com:587`, STARTTLS, `login`, mesma *app password* do IMAP | O primeiro envio falhou com `535-5.7.8` porque o campo SMTP tinha outra password (14 caracteres em vez dos 19 da app password) |
| «Connect with Google» e «Connect with Microsoft» desativados: sem `GOOGLE_OAUTH_CLIENT_ID` nem `AZURE_APP_ID` | `.env` do staging; `app/javascript/dashboard/routes/dashboard/settings/inbox/channels/Email.vue:25,32`; o ID Google é lido do ambiente em `app/views/layouts/vueapp.html.erb:43` |
| «Forward to Email» desativado: sem `MAILER_INBOUND_EMAIL_DOMAIN` | `app/views/api/v1/models/_inbox.json.jbuilder:96` |
| Sem SMTP de sistema: convites de agentes, reposição de password e notificações por email não saem | `.env` sem `SMTP_*`/`MAILER_*`; tarefa morta `Devise::Mailer#reset_password_instructions` (Broken pipe) de 2026-11-27 17:48 no Sidekiq |
| Token da inbox WhatsApp expirado (`code=190 subcode=463`) | Log do `Channels::Whatsapp::HealthSyncJob`, 2026-11-27 18:00 |
