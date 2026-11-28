# Q4 (referencia do anuncio Click-to-WhatsApp) (resultados: docs/chatwoot/testes/2026-11-28-avaliacao-i3m.md § 4).
# Injeta no servico do Chatwoot um webhook Cloud API com `referral`; mensagem de texto, sem chamadas a Meta. Apaga tudo no fim.
# Correr no contentor rails: rails runner /tmp/q4_referencia_anuncio.rb </dev/null
ACCOUNT_ID = 3
TAG = "zzq4#{SecureRandom.hex(3)}".freeze
created = {}

begin
  inbox = Inbox.where(account_id: ACCOUNT_ID, channel_type: 'Channel::Whatsapp').first!
  puts "WhatsApp inbox: id=#{inbox.id} provider=#{inbox.channel.provider}"
  raise "provider nao suportado neste teste: #{inbox.channel.provider}" unless inbox.channel.provider == 'whatsapp_cloud'

  wa_id = "35190#{rand(1_000_000..9_999_999)}"
  wamid = "wamid.#{TAG}"
  ctwa_clid = "#{TAG}_CTWA_CLID_ARAkQ2b4"

  # Shape of the Cloud API webhook for a message that started from a Click-to-WhatsApp ad
  # (developers.facebook.com/docs/whatsapp/cloud-api/webhooks/payload-examples#received-message-triggered-by-click-to-whatsapp-ads)
  params = {
    object: 'whatsapp_business_account',
    entry: [{
      id: 'WABA_ID',
      changes: [{
        field: 'messages',
        value: {
          messaging_product: 'whatsapp',
          metadata: { display_phone_number: '000', phone_number_id: inbox.channel.provider_config['phone_number_id'] },
          contacts: [{ profile: { name: "#{TAG} lead anuncio" }, wa_id: wa_id }],
          messages: [{
            from: wa_id,
            id: wamid,
            timestamp: Time.current.to_i.to_s,
            type: 'text',
            text: { body: "#{TAG} Ola, vi o anuncio do T3" },
            referral: {
              source_url: 'https://fb.me/zzq4test',
              source_id: '120200000000000000',
              source_type: 'ad',
              headline: 'T3 na Reboleira',
              body: 'Visite hoje',
              media_type: 'image',
              image_url: 'https://example.invalid/ad.jpg',
              ctwa_clid: ctwa_clid
            }
          }]
        }
      }]
    }]
  }.with_indifferent_access

  Whatsapp::IncomingMessageWhatsappCloudService.new(inbox: inbox, params: params).perform

  message = Message.find_by!(source_id: wamid)
  created[:conversation] = message.conversation_id
  created[:contact] = message.sender_id
  referral = message.content_attributes['referral'] || {}
  puts "mensagem criada: id=#{message.id} conversa=#{message.conversation.display_id}"
  puts "content_attributes.referral guardado: #{referral.present?}"
  puts "chaves do referral: #{referral.keys.sort.inspect}"
  puts "ctwa_clid igual ao enviado: #{referral['ctwa_clid'] == ctwa_clid}"
  webhook_referral = message.webhook_data.dig(:content_attributes, :referral) || message.webhook_data.dig(:content_attributes, 'referral')
  puts "referral no payload de webhook/agent bot: #{webhook_referral.present?} (ctwa_clid=#{webhook_referral.to_h['ctwa_clid'] == ctwa_clid})"
  puts "conversation.additional_attributes: #{message.conversation.additional_attributes.inspect}"
  puts "contact.additional_attributes: #{message.sender.additional_attributes.inspect}"
ensure
  Conversation.where(id: created[:conversation]).find_each(&:destroy!) if created[:conversation]
  Contact.where(id: created[:contact]).find_each(&:destroy!) if created[:contact]
  puts "Limpeza: mensagens=#{Message.where('source_id LIKE ?', 'wamid.zzq4%').count} contactos=#{Contact.where('name LIKE ?', 'zzq4%').count}"
end
