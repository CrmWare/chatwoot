# Q2 (devolucao ao bot) e Q3 (rascunho como nota privada) (resultados: docs/chatwoot/testes/2026-11-28-avaliacao-i3m.md §§ 2-3).
# O bot de teste aponta para um endereco .invalid: o payload que o Chatwoot tenta enviar le-se nos logs
# (Enqueued AgentBots::WebhookJob). A falha de entrega reabre conversas pendentes (lib/webhooks/trigger.rb).
# Correr no contentor rails: rails runner /tmp/q2_q3_bot_e_notas.rb </dev/null
require 'net/http'
require 'json'

ACCOUNT_ID = 3
TAG = "zzq23#{SecureRandom.hex(3)}".freeze
created = {}

def api(method, token, path, body = nil)
  http = Net::HTTP.new('127.0.0.1', 3000)
  klass = { get: Net::HTTP::Get, post: Net::HTTP::Post, delete: Net::HTTP::Delete }.fetch(method)
  request = klass.new("/api/v1/accounts/#{ACCOUNT_ID}#{path}")
  request['api_access_token'] = token
  request['X-Forwarded-Proto'] = 'https'
  request['Host'] = URI(ENV.fetch('FRONTEND_URL')).host
  request['Content-Type'] = 'application/json'
  request.body = body.to_json if body
  response = http.request(request)
  parsed = begin
    JSON.parse(response.body)
  rescue JSON::ParserError
    {}
  end
  [response.code.to_i, parsed]
end

def state(conversation)
  conversation.reload
  "status=#{conversation.status} assignee=#{conversation.assignee&.name || '-'} ai_assignee=#{conversation.ai_assignee&.name || '-'}"
end

def notifications_for(user, since)
  Notification.where(user: user).where('created_at >= ?', since).order(:id).map do |n|
    "#{n.notification_type}(#{n.primary_actor_type}##{n.primary_actor_id})"
  end
end

def step(title)
  sleep 6 # let sidekiq run listeners before the next action
  puts "\n## #{title}  [#{Time.current.utc.iso8601}]"
end

begin
  account = Account.find(ACCOUNT_ID)
  t0 = Time.current
  puts "MARK_START #{t0.utc.iso8601} TAG=#{TAG}"

  consultant = User.new(name: "#{TAG} consultor", email: "#{TAG}-consultor@example.invalid", password: "Aa1!#{SecureRandom.hex(16)}")
  consultant.skip_confirmation!
  consultant.save!
  AccountUser.create!(account: account, user: consultant, role: :agent)
  created[:user] = consultant.id

  inbox = Inbox.create!(account: account, name: "#{TAG} inbox com bot", channel: Channel::Api.create!(account: account))
  created[:inbox] = inbox.id
  InboxMember.create!(user: consultant, inbox: inbox)

  bot = AgentBot.create!(account: account, name: "#{TAG} bot", outgoing_url: "https://#{TAG}.invalid/hook")
  created[:bot] = bot.id
  AgentBotInbox.create!(account: account, inbox: inbox, agent_bot: bot, status: :active)
  bot_token = bot.access_token.token
  user_token = consultant.access_token.token

  contact = Contact.create!(account: account, name: "#{TAG} lead teste")
  created[:contact] = contact.id
  contact_inbox = ContactInbox.create!(contact: contact, inbox: inbox, source_id: SecureRandom.uuid)

  step '0. Lead escreve; conversa nova numa inbox com bot ativo'
  conversation = Conversation.create!(account: account, inbox: inbox, contact: contact, contact_inbox: contact_inbox)
  conversation.messages.create!(account: account, inbox: inbox, message_type: :incoming, sender: contact, content: "#{TAG} M1 ola")
  id = conversation.display_id
  puts state(conversation)

  step '1. Bot passa ao humano (toggle_status open com token do bot = bot_handoff)'
  code, = api(:post, bot_token, "/conversations/#{id}/toggle_status", { status: 'open' })
  puts "HTTP #{code} -> #{state(conversation)}"

  step '2. Consultor atribui a si proprio'
  code, = api(:post, user_token, "/conversations/#{id}/assignments", { assignee_id: consultant.id })
  puts "HTTP #{code} -> #{state(conversation)}"

  step '3. Consultor "Marcar como pendente" (devolve ao bot)'
  code, = api(:post, user_token, "/conversations/#{id}/toggle_status", { status: 'pending' })
  puts "HTTP #{code} -> #{state(conversation)}"

  step '4. Lead escreve outra vez com a conversa pendente (bot devia retomar)'
  conversation.messages.create!(account: account, inbox: inbox, message_type: :incoming, sender: contact, content: "#{TAG} M2 ainda ai?")
  puts state(conversation)

  step '5. Q3: bot cria rascunho como nota privada'
  code, note = api(:post, bot_token, "/conversations/#{id}/messages",
                   { content: "#{TAG} RASCUNHO: Temos T3 na Reboleira, quer visitar?", private: true, message_type: 'outgoing' })
  puts "HTTP #{code} note_id=#{note['id']} private=#{note['private']}"

  step '6. Q3: aprovar - bot tenta apagar a nota'
  code, = api(:delete, bot_token, "/conversations/#{id}/messages/#{note['id']}")
  puts "bot DELETE nota -> HTTP #{code}"

  step '7. Q3: aprovar - bot publica a mensagem aprovada'
  code, sent = api(:post, bot_token, "/conversations/#{id}/messages",
                   { content: "#{TAG} Temos T3 na Reboleira, quer visitar?", message_type: 'outgoing' })
  puts "HTTP #{code} message_id=#{sent['id']} private=#{sent['private']} sender_type=#{sent.dig('sender', 'type')}"

  step '8. Q3: aprovar - consultor apaga a nota (token de utilizador)'
  code, = api(:delete, user_token, "/conversations/#{id}/messages/#{note['id']}")
  note_after = Message.find(note['id'])
  puts "consultor DELETE nota -> HTTP #{code}; nota agora: content=#{note_after.content.inspect} deleted=#{note_after.content_attributes['deleted']}"

  step '9. Estado final e notificacoes geradas para o consultor'
  puts state(conversation)
  puts "notificacoes: #{notifications_for(consultant, t0).inspect}"
  puts "mensagens: #{conversation.messages.order(:id).map { |m| "#{m.message_type}#{m.private ? '(nota)' : ''}:#{m.content.to_s[0, 30]}" }.inspect}"
  puts "MARK_END #{Time.current.utc.iso8601}"
ensure
  sleep 3
  Notification.where(user_id: created[:user]).delete_all if created[:user]
  Conversation.where(inbox_id: created[:inbox]).find_each(&:destroy!) if created[:inbox]
  Contact.where(id: created[:contact]).find_each(&:destroy!) if created[:contact]
  AgentBotInbox.where(inbox_id: created[:inbox]).delete_all if created[:inbox]
  Inbox.where(id: created[:inbox]).find_each(&:destroy!) if created[:inbox]
  AgentBot.where(id: created[:bot]).find_each(&:destroy!) if created[:bot]
  if created[:user]
    # delete_all skips AccountUser callbacks: Agents::DestroyJob would run after the user is gone and die with nil
    AccountUser.where(user_id: created[:user]).delete_all
    User.where(id: created[:user]).find_each(&:destroy!)
  end
  leftovers = {
    users: User.where('email LIKE ?', 'zzq23%').count, inboxes: Inbox.where('name LIKE ?', 'zzq23%').count,
    contacts: Contact.where('name LIKE ?', 'zzq23%').count, bots: AgentBot.where('name LIKE ?', 'zzq23%').count
  }
  puts "\nLimpeza: restos -> #{leftovers}"
end
