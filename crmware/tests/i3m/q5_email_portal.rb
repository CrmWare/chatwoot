# Q5 (email de portal ate a conversa) (resultados: docs/chatwoot/testes/2026-11-28-avaliacao-i3m.md § 5).
# ENVIA UM EMAIL REAL: da caixa de leads para ela propria, com o lead em Reply-To. Mede o tempo ate a conversa.
# Correr no contentor rails: rails runner /tmp/q5_email_portal.rb </dev/null
ACCOUNT_ID = 3
TAG = "zzq5#{SecureRandom.hex(3)}".freeze
LEAD_EMAIL = "#{TAG}-lead@example.invalid".freeze
created = {}

begin
  inbox = Inbox.where(account_id: ACCOUNT_ID, channel_type: 'Channel::Email').first!
  channel = inbox.channel
  puts "Inbox de leads: id=#{inbox.id} #{channel.email} imap=#{channel.imap_address}"

  # Portal-style lead notification: sent by the portal's mailbox, lead in Reply-To and in the body.
  mail = Mail.new
  mail.from = "Portal Teste <#{channel.email}>"
  mail.to = channel.email
  mail.reply_to = "Ana Lead Teste <#{LEAD_EMAIL}>"
  mail.subject = "#{TAG} Novo contacto para o seu anuncio ref. C21-12345 (T3 Reboleira)"
  mail.body = <<~BODY
    Recebeu um novo contacto atraves do portal.

    Anuncio: T3 na Reboleira - ref. C21-12345
    Nome: Ana Lead Teste
    Email: #{LEAD_EMAIL}
    Telefone: +351 910 000 000
    Mensagem: Ola, gostaria de agendar uma visita ao T3.
  BODY
  mail.delivery_method :smtp, address: channel.smtp_address, port: channel.smtp_port, domain: channel.smtp_domain,
                              user_name: channel.smtp_login, password: channel.smtp_password,
                              authentication: channel.smtp_authentication, enable_starttls_auto: true
  mail.deliver!
  sent_at = Time.current
  puts "Enviado: #{sent_at.utc.iso8601} message_id=#{mail.message_id}"

  conversation = nil
  60.times do
    sleep 5
    # rails runner keeps the query cache on: without uncached every poll returns the first (empty) result
    conversation = ActiveRecord::Base.uncached do
      contact = Contact.find_by(account_id: ACCOUNT_ID, email: LEAD_EMAIL)
      contact && Conversation.find_by(contact_id: contact.id, inbox_id: inbox.id)
    end
    break if conversation
  end

  if conversation
    created[:conversation] = conversation.id
    created[:contact] = conversation.contact_id
    first = conversation.messages.order(:id).first
    puts "Conversa criada: #{conversation.created_at.utc.iso8601} (#{(conversation.created_at - sent_at).round(1)} s depois do envio)"
    puts "Via: #{first.content_attributes.dig('email', 'from').inspect} -> IMAP (#{channel.imap_address}); source_id=#{first.source_id}"
    puts "Contacto: nome=#{conversation.contact.name.inspect} email=#{conversation.contact.email.inspect}"
    puts "Assunto guardado: #{conversation.additional_attributes['mail_subject'].inspect}"
  else
    puts "Sem conversa ao fim de 300 s"
  end
ensure
  Conversation.where(id: created[:conversation]).find_each do |conversation|
    # Without this the IMAP fetch (SINCE yesterday) re-imports the email; Conversations::DeleteService does the same
    Imap::DeletedMessageTracker.new(inbox: conversation.inbox).record(conversation.messages.incoming.pluck(:source_id))
    conversation.destroy!
  end
  if created[:contact]
    contact = Contact.find_by(id: created[:contact])
    company_id = contact&.company_id
    contact&.destroy!
    company = Company.find_by(id: company_id)
    company.destroy! if company && company.domain == 'example.invalid' && company.contacts.none?
  end
  puts "Limpeza: contactos=#{Contact.where(email: LEAD_EMAIL).count} empresas_teste=#{Company.where(domain: 'example.invalid').count}"
end
