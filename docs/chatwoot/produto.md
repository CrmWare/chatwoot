# Como funciona o produto

Referência de código: `chatwoot/chatwoot` @ [`73df3a6103`](https://github.com/chatwoot/chatwoot/tree/73df3a610359a4c12e754ac254f98d36bafe6d09). Os caminhos abaixo são relativos à raiz do repositório nessa revisão. Ao mudar de revisão, confirmar os caminhos e atualizar o SHA.

Voltar ao [índice](README.md).

## 1. Conceitos e fluxo principal

| Conceito | O que é | Onde vive |
|---|---|---|
| Installation | A instância inteira; configuração global em `InstallationConfig` (Super Admin) | `app/models/installation_config.rb`, `config/installation_config.yml` |
| Account | Tenant. Agentes, inboxes, contactos e conversas pertencem a uma conta. Feature flags por conta | `app/models/account.rb` (`feature_flags`, `feature_flags_ext_1`), `config/features.yml` |
| Inbox + Channel | Ponto de entrada de mensagens. Cada inbox tem um canal (web widget, API, email, WhatsApp, Facebook, Instagram, Telegram, Line, SMS, Twilio, TikTok, Twitter) | `app/models/inbox.rb`, `app/models/channel/` |
| Contact / ContactInbox | Pessoa externa; `ContactInbox` liga o contacto a um inbox (source_id) | `app/models/contact.rb`, `app/models/contact_inbox.rb` |
| Conversation / Message | Conversa num inbox, com estado (open, pending, snoozed, resolved), atribuição a agente/equipa, labels, atributos | `app/models/conversation.rb`, `app/models/message.rb` |
| Agent / Team | Utilizadores da conta (papel administrator/agent; custom roles em Enterprise) e equipas | `app/models/account_user.rb`, `app/models/team.rb` |
| Agent Bot | Bot externo que recebe eventos e responde via API | `app/models/agent_bot.rb`, `app/listeners/agent_bot_listener.rb` |
| Captain | Assistente de IA (Enterprise) | `enterprise/app/` (models/services `captain`), `lib/integrations/captain` |

**Fluxo de eventos.** Alterações nos modelos disparam eventos via `app/dispatchers/` (síncrono e assíncrono). Os *listeners* em `app/listeners/` reagem: `webhook_listener.rb` envia webhooks, `agent_bot_listener.rb` notifica agent bots, outros tratam notificações, automações, relatórios e ActionCable (tempo real no dashboard). Integrações externas devem subscrever estes eventos **através de webhooks ou agent bots**, não acrescentando listeners ao core.

## 2. Configuração nativa

Antes de desenvolver, verificar estes níveis, por esta ordem:

1. **Definições da conta (UI)** — automações, macros, canned responses, custom attributes, labels, SLA, assignment policies, CSAT, horário de funcionamento, integrações. Frontend em `app/javascript/dashboard/routes/dashboard/settings/`.
2. **Feature flags por conta** — lista em `config/features.yml` (ativadas pelo Super Admin → Accounts). Algumas são Enterprise/premium.
3. **Configuração da instalação (Super Admin)** — `config/installation_config.yml` (branding, limites, chaves de integração, plano). Ecrã Super Admin → Settings/Configs.
4. **Variáveis de ambiente** — `.env.example` documenta as suportadas (ex.: `DISABLE_ENTERPRISE`, armazenamento, SMTP, Redis, OpenSearch).

## 3. Interfaces de extensão, por estabilidade

Ordenadas da mais estável (preferir) para a menos estável (evitar). A estabilidade descreve o risco numa atualização.

### Nível A — Interfaces públicas documentadas

| Interface | Para quê | Evidência |
|---|---|---|
| **Application API** (`/api/v1/accounts/:id/...`) | Ler/escrever conversas, contactos, mensagens, inboxes, etc. com token de utilizador ou de bot | `swagger/` (OpenAPI), `app/controllers/api/v1/accounts/` |
| **Platform API** (`/platform/api/v1/...`) | Gerir contas, utilizadores e agent bots a nível de instalação (Platform App token) | `app/controllers/platform/api/v1/` |
| **Client/Public API** (`/public/api/v1/...`) | Construir interfaces próprias de cliente final sobre um inbox de API | `app/controllers/public/api/v1/` |
| **Webhooks** | Receber eventos da conta num serviço externo; assinados com HMAC-SHA256 (`X-Chatwoot-Signature`) | Eventos aceites em `app/models/webhook.rb:33` (`ALLOWED_WEBHOOK_EVENTS`); [guia oficial](https://www.chatwoot.com/hc/user-guide/articles/1677693021-how-to-use-webhooks). Nota: o guia lista menos eventos do que o código — o código é a fonte de verdade |
| **Agent Bots** | Automatizar respostas/triagem com um serviço externo que recebe eventos e responde pela API | `app/models/agent_bot.rb`, `app/listeners/agent_bot_listener.rb` |
| **Dashboard Apps** | Embutir uma aplicação externa (iframe) no painel da conversa, recebendo contexto da conversa/contacto | `app/models/dashboard_app.rb`, `app/controllers/api/v1/accounts/dashboard_apps_controller.rb` |
| **SDK do widget** (`window.$chatwoot`) | Identificar utilizadores, definir atributos/labels, controlar o widget no site | `app/javascript/sdk/`, `app/controllers/api/v1/widget/` |
| **Inbox de canal API** | Ligar um canal não suportado nativamente: mensagens entram pela API e saem por webhook do canal | `app/models/channel/api.rb` |

### Nível B — Integrações nativas configuráveis

Integrações disponibilizadas pelo produto e ativadas por conta (Slack, Dialogflow, Google Translate, Linear, Shopify, Notion, OpenAI, Dyte, etc.). Catálogo em `config/integration/apps.yml`, implementação em `lib/integrations/` e `app/models/integrations/hook.rb`. Estáveis enquanto o upstream as mantiver; verificar notas de versão por descontinuações.

### Nível C — Interfaces internas (evitar; exigem registo de desvio)

| Mecanismo | Como funciona | Risco na atualização |
|---|---|---|
| **Overlay `custom/`** | Se existir o diretório `custom/` na raiz, `ChatwootApp.extensions` passa a `%w[enterprise custom]` e os pontos `prepend_mod_with`/`include_mod_with` procuram também módulos `Custom::<Classe>` (`lib/chatwoot_app.rb`, `config/initializers/01_inject_enterprise_edition_module.rb`). **Atenção:** nesta revisão `config/application.rb` só adiciona `enterprise/` aos load paths; usar `custom/` exige também carregar esses ficheiros, o que é uma alteração adicional ao core | Diretório novo sem conflitos, mas depende de assinaturas de métodos internos que mudam sem aviso e do ponto de carregamento. Falhas só aparecem em runtime/testes |
| **Monkey-patch / prepend de classes core** | Sobrepor métodos de modelos, serviços ou controladores | Igual ao anterior, sem o ponto de injeção oficial |
| **Leitura/escrita direta na BD** | Consultas SQL às tabelas do Chatwoot | Schema muda entre versões (`db/schema.rb`); migrações podem partir queries |
| **Alterações ao core (fork)** | Editar ficheiros em `app/`, `lib/`, `enterprise/`, frontend | Conflitos de merge a cada atualização; custo cresce com a divergência |

Regra: qualquer opção de nível C só avança com decisão explícita da equipa, registada em [atualizacao.md](atualizacao.md#1-registo-de-desvios-locais) com a dependência exata e o teste que a protege.

## 4. Edições

- **Community vs Enterprise.** O código Enterprise está em `enterprise/` (licença própria em `enterprise/LICENSE`). `ChatwootApp.enterprise?` é verdadeiro se `enterprise/` existir e `DISABLE_ENTERPRISE` não estiver definido (`lib/chatwoot_app.rb`).
- **Funcionalidades pagas self-hosted** dependem ainda do plano: `ChatwootApp.self_hosted_paid?` exige plano `premium` ou `enterprise` (`ChatwootHub.pricing_plan`, `INSTALLATION_PRICING_PLAN`).
- Extensões Enterprise entram no core por `prepend_mod_with` (92 pontos em `app/` nesta revisão). Ao avaliar uma alteração ao core, procurar sempre em `app/` **e** `enterprise/`.

## 5. Fontes oficiais

- Repositório: https://github.com/chatwoot/chatwoot
- Notas de versão: https://github.com/chatwoot/chatwoot/releases (ex.: [v4.20.1](https://github.com/chatwoot/chatwoot/releases/tag/v4.20.1) — Ruby 3.4.13 obrigatório para instalações não-Docker)
- Guia de webhooks: https://www.chatwoot.com/hc/user-guide/articles/1677693021-how-to-use-webhooks
- Especificação da API: `swagger/swagger.json` na revisão de referência
