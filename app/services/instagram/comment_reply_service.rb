# CrmWare (i3m #73): a reply in an Instagram comment conversation. It goes only to the explicit
# target (`i3m_comentario`, an incoming comment of the conversation) and destination (`i3m_destino`):
# public through the Comments API, private through the messages endpoint with the comment as the
# recipient. Every message claims its attempt before the POST, and a request that may have reached
# Meta is never sent again. Logs carry ids, classes and error codes only.
class Instagram::CommentReplyService
  # Raised only when the reply provably did not reach Meta. SendReplyJob retries it with backoff.
  class Deferred < StandardError; end

  DESTINOS = %w[publica privada].freeze
  PRIVATE_REPLY_WINDOW = 7.days
  RATE_LIMIT_CODES = [4, 17, 32, 613].freeze
  TOKEN_CODES = [102, 190].freeze
  # Meta's transient errors (1 API Unknown, 2 API Service): an answer with them proves the request was
  # not accepted, so it is retried (controller ruling on review M2, over Decision 1's literal list).
  TRANSIENT_CODES = [1, 2].freeze
  # Account-level permission errors come without a subcode; with one, Meta refuses this recipient.
  PERMISSION_CODES = [10, *200..299].freeze
  COMMENT_GONE_CODE = 100
  # Raised while connecting, before any byte of the request is written. Anything else (TLS errors
  # included: OpenSSL raises SSLError on an EOF after the server read the request) may hide an
  # accepted reply.
  NOT_SENT_ERRORS = [Errno::ECONNREFUSED, Errno::EHOSTUNREACH, Errno::ENETUNREACH, SocketError, Net::OpenTimeout].freeze

  pattr_initialize [:message!, :channel!]

  def perform
    destino = message.content_attributes['i3m_destino']
    comment_id = message.content_attributes['i3m_comentario']
    return unless valid?(destino, comment_id)

    @private = destino == 'privada'
    @target = message.conversation.instagram_comment_target(comment_id)
    send_reply(comment_id)
  rescue Deferred
    raise
  rescue StandardError => e
    unexpected_error(e)
  end

  private

  # Before the POST nothing reached Meta, so the reply is retried. After it, Meta may have accepted
  # it: uncertain, and never handed to Sidekiq, whose retry would POST again.
  def unexpected_error(error)
    return defer("unexpected #{error.class} before the POST") unless @posted

    Rails.logger.error("Instagram comment reply uncertain: #{error.class} : message ##{message.id}")
    claim_class.where(id: @claim.id, estado: 'em_curso').update_all(estado: 'incerta', updated_at: Time.current) # rubocop:disable Rails/SkipsModelValidations
  end

  def valid?(destino, comment_id)
    if DESTINOS.exclude?(destino) || !comment_id.is_a?(String) || comment_id.blank?
      fail_reply('i3m:destino_em_falta')
    elsif message.conversation.instagram_comment_target(comment_id).blank?
      fail_reply('i3m:alvo_invalido')
    elsif message.content.blank? || message.attachments.any?
      # The Comments API only accepts text. Fail explicitly instead of publishing the text
      # and silently dropping the attachments.
      fail_reply('Instagram comment replies support text only; attachments are not supported.')
    else
      return true
    end
    false
  end

  def send_reply(comment_id)
    case claim_class.claim!(message, comment_id)
    when :busy then return
    when :taken then return fail_reply('i3m:privada_ja_enviada')
    end

    @claim = claim_class.for_message(message, comment_id)
    return unless sendable?(comment_id)

    response = post(comment_id)
    handle_response(response, comment_id) if response
  end

  def claim_class
    @private ? CrmwareInstagramPrivateReply : CrmwareInstagramPublicReply
  end

  def post(comment_id)
    url, body = if @private
                  ["#{channel.base_uri}/#{channel.instagram_id.presence || 'me'}/messages",
                   { recipient: { comment_id: comment_id }, message: { text: message.outgoing_content } }]
                else
                  ["#{channel.base_uri}/#{comment_id}/replies", { message: message.outgoing_content }]
                end
    @posted = true
    HTTParty.post(url, query: { access_token: channel.access_token }, body: body, timeout: 10)
  rescue *NOT_SENT_ERRORS => e
    defer("transport #{e.class}")
  rescue StandardError => e
    uncertain(e.class)
  end

  # The state is read before every send. Unknown defers the send; hidden or removed fails it.
  def sendable?(comment_id)
    state = read_state(comment_id)
    case state.estado
    when 'escondido' then fail_reply('i3m:comentario_escondido', release: true)
    when 'apagado' then fail_reply('i3m:comentario_removido', release: true)
    when 'indisponivel' then unavailable
    else return in_window?(state.criado_em)
    end
    false
  end

  # While Meta cannot be read, the stored creation time still ends a private reply after 7 days.
  def unavailable
    stored = Time.zone.parse(@target.content_attributes['instagram_comment_created_at'].to_s) if @private
    return fail_reply('i3m:fora_do_prazo', release: true) if stored && stored <= PRIVATE_REPLY_WINDOW.ago

    defer('comment state unavailable')
  rescue ArgumentError
    defer('comment state unavailable')
  end

  def in_window?(created_at)
    return true unless @private

    defer('comment creation time unknown') if created_at.blank?
    return true if created_at > PRIVATE_REPLY_WINDOW.ago

    fail_reply('i3m:fora_do_prazo', release: true)
    false
  end

  def read_state(comment_id)
    Instagram::CommentState.new(channel, comment_id, media_id: @target.content_attributes['instagram_media_id']).read
  end

  def handle_response(response, comment_id)
    parsed = parsed_body(response)
    external_id = accepted_id(response, parsed)
    return accepted(external_id) if external_id
    return defer('rate limited, http 429') if response.code.to_i == 429

    code = refusal_code(response, parsed)
    code ? refused(code, parsed.dig('error', 'error_subcode'), comment_id) : uncertain("http #{response.code.to_i}")
  end

  def accepted_id(response, parsed)
    id_key = @private ? 'message_id' : 'id'
    return unless response.success? && parsed.is_a?(Hash) && parsed['error'].blank?

    parsed[id_key] if parsed[id_key].is_a?(String) && parsed[id_key].present?
  end

  # Only a 4xx with a Meta error code proves the request was refused. A 2xx without an id, a 5xx
  # or an unreadable answer may hide an accepted reply.
  def refusal_code(response, parsed)
    return if response.success? || response.code.to_i >= 500 || !parsed.is_a?(Hash) || !parsed['error'].is_a?(Hash)

    code = parsed.dig('error', 'code')
    code if code.is_a?(Integer)
  end

  def parsed_body(response)
    response.parsed_response
  rescue JSON::ParserError
    nil
  end

  def accepted(external_id)
    @claim.update!(estado: 'enviada')
    message.update!(source_id: external_id)
  end

  # The message stays without source_id for the reconciliation and is never sent again.
  def uncertain(reason)
    Rails.logger.warn("Instagram comment reply uncertain: #{reason} : message ##{message.id}")
    @claim.update!(estado: 'incerta')
    nil
  end

  def refused(code, subcode, comment_id)
    channel.authorization_error! if code == 190
    return defer("refused before acceptance, error_code #{code}") if not_accepted?(code, subcode)
    return confirm_gone(comment_id) if code == COMMENT_GONE_CODE

    refuse(code)
  end

  def not_accepted?(code, subcode)
    [RATE_LIMIT_CODES, TOKEN_CODES, TRANSIENT_CODES].any? { |codes| codes.include?(code) } ||
      (PERMISSION_CODES.include?(code) && subcode.blank?)
  end

  # A 100 alone proves nothing: only a read that no longer finds the comment, or finds it hidden, does.
  def confirm_gone(comment_id)
    case read_state(comment_id).estado
    when 'apagado' then fail_reply('i3m:comentario_removido', release: true)
    when 'escondido' then fail_reply('i3m:comentario_escondido', release: true)
    when 'indisponivel' then defer('comment state unavailable after error_code 100')
    else refuse(COMMENT_GONE_CODE)
    end
  end

  # A refused private reply keeps the comment claimed (Decision 8); a refused public reply published
  # nothing, so the agent may retry it.
  def refuse(code)
    Rails.logger.error("Instagram comment reply refused: error_code #{code} : message ##{message.id}")
    @private ? @claim.update!(estado: 'recusada') : @claim.destroy!
    fail_reply("i3m:recusa:#{code}")
  end

  def defer(reason)
    Rails.logger.warn("Instagram comment reply deferred: #{reason} : message ##{message.id}")
    @claim&.update!(estado: 'adiada')
    raise Deferred, "Instagram comment reply deferred for message ##{message.id}"
  end

  def fail_reply(error, release: false)
    @claim&.destroy! if release
    Messages::StatusUpdateService.new(message, 'failed', error).perform
  end
end
