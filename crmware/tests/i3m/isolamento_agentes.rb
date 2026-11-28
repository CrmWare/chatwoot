# Isolamento de agentes na mesma conta (resultados: docs/chatwoot/testes/2026-11-28-avaliacao-i3m.md § 1).
# Cria 2 agentes, 2 inboxes API e uma conversa na inbox A; chama a API como cada agente; apaga tudo no fim.
# Correr no contentor rails: rails runner /tmp/isolamento_agentes.rb </dev/null
require 'net/http'
require 'json'

ACCOUNT_ID = 3
TAG = "zziso#{SecureRandom.hex(3)}".freeze
created = {}

def api_get(token, path)
  http = Net::HTTP.new('127.0.0.1', 3000)
  request = Net::HTTP::Get.new("/api/v1/accounts/#{ACCOUNT_ID}#{path}")
  request['api_access_token'] = token
  request['X-Forwarded-Proto'] = 'https'
  request['Host'] = URI(ENV.fetch('FRONTEND_URL')).host
  response = http.request(request)
  [response.code.to_i, response.body.to_s]
end

def make_agent(account, label)
  user = User.new(name: "#{TAG} agent #{label}", email: "#{TAG}-#{label.downcase}@example.invalid",
                  password: "Aa1!#{SecureRandom.hex(16)}")
  user.skip_confirmation!
  user.save!
  AccountUser.create!(account: account, user: user, role: :agent)
  user
end

begin
  account = Account.find(ACCOUNT_ID)

  agent_a = make_agent(account, 'A')
  agent_b = make_agent(account, 'B')
  created[:users] = [agent_a.id, agent_b.id]

  inbox_a = Inbox.create!(account: account, name: "#{TAG} inbox A", channel: Channel::Api.create!(account: account))
  inbox_b = Inbox.create!(account: account, name: "#{TAG} inbox B", channel: Channel::Api.create!(account: account))
  created[:inboxes] = [inbox_a.id, inbox_b.id]
  InboxMember.create!(user: agent_a, inbox: inbox_a)
  InboxMember.create!(user: agent_b, inbox: inbox_b)

  contact = Contact.create!(account: account, name: "#{TAG} Contacto Teste", email: "#{TAG}-contact@example.invalid")
  created[:contact] = contact.id
  contact_inbox = ContactInbox.create!(contact: contact, inbox: inbox_a, source_id: SecureRandom.uuid)
  conversation = Conversation.create!(account: account, inbox: inbox_a, contact: contact, contact_inbox: contact_inbox)
  conversation.messages.create!(account: account, inbox: inbox_a, message_type: :incoming, sender: contact,
                                content: "#{TAG} mensagem secreta")
  Note.create!(account: account, contact: contact, user: agent_a, content: "#{TAG} nota privada do agente A")

  checks = {
    '1. Contacto na lista de Contactos' => ->(t) { api_get(t, '/contacts?sort=-last_activity_at') },
    '2. Contacto na pesquisa de contactos' => ->(t) { api_get(t, "/contacts/search?q=#{TAG}") },
    '3. Conversa em Todas (assignee_type=all)' => ->(t) { api_get(t, '/conversations?assignee_type=all&status=all') },
    '4. Conversa/mensagem na pesquisa global' => ->(t) { api_get(t, "/search?q=#{TAG}") },
    '5. Conversa por link direto' => ->(t) { api_get(t, "/conversations/#{conversation.display_id}") },
    '5b. Mensagens da conversa por link direto' => ->(t) { api_get(t, "/conversations/#{conversation.display_id}/messages") },
    '6. Conversas na ficha do contacto' => ->(t) { api_get(t, "/contacts/#{contact.id}/conversations") },
    '7. Notas do contacto' => ->(t) { api_get(t, "/contacts/#{contact.id}/notes") }
  }

  markers = {
    '1. Contacto na lista de Contactos' => "#{TAG} Contacto",
    '2. Contacto na pesquisa de contactos' => "#{TAG} Contacto",
    '3. Conversa em Todas (assignee_type=all)' => "\"id\":#{conversation.display_id},",
    '4. Conversa/mensagem na pesquisa global' => 'mensagem secreta',
    '5. Conversa por link direto' => 'mensagem secreta',
    '5b. Mensagens da conversa por link direto' => 'mensagem secreta',
    '6. Conversas na ficha do contacto' => "\"id\":#{conversation.display_id},",
    '7. Notas do contacto' => 'nota privada'
  }

  # Contact list is paginated; make sure the test contact is the most recent one.
  contact.update!(last_activity_at: Time.current)

  puts format('%-45s | %-22s | %-22s', 'Teste', 'Agente A (controlo)', 'Agente B')
  checks.each do |name, call|
    row = [agent_a, agent_b].map do |agent|
      status, body = call.call(agent.access_token.token)
      found = body.include?(markers[name])
      "HTTP #{status} #{found ? 'VISIVEL' : 'nao visivel'}"
    end
    puts format('%-45s | %-22s | %-22s', name, *row)
  end
ensure
  Conversation.where(inbox_id: created[:inboxes]).find_each(&:destroy!) if created[:inboxes]
  if created[:contact]
    contact = Contact.find_by(id: created[:contact])
    company_id = contact&.company_id
    contact&.destroy!
    company = Company.find_by(id: company_id)
    company.destroy! if company && company.domain == 'example.invalid' && company.contacts.none?
  end
  Inbox.where(id: created[:inboxes]).find_each(&:destroy!) if created[:inboxes]
  if created[:users]
    # delete_all skips AccountUser callbacks: Agents::DestroyJob would run after the user is gone and die with nil
    AccountUser.where(user_id: created[:users]).delete_all
    User.where(id: created[:users]).find_each(&:destroy!)
  end
  leftovers = {
    users: User.where('email LIKE ?', 'zziso%').count,
    inboxes: Inbox.where('name LIKE ?', 'zziso%').count,
    contacts: Contact.where('name LIKE ?', 'zziso%').count,
    companies: Company.where(domain: 'example.invalid').count
  }
  puts "Limpeza: restos -> #{leftovers}"
end
