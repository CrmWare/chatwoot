class Instagram::SendOnInstagramService < Instagram::BaseSendService
  # CrmWare (i3m #73): raised when a comment reply provably did not reach Meta (state unavailable,
  # connection refused, rate limit, token or permission error). SendReplyJob retries it with backoff.
  class Deferred < StandardError; end

  DESTINOS = %w[publica privada].freeze
  PRIVATE_REPLY_WINDOW = 7.days
  RATE_LIMIT_CODES = [4, 17, 32, 613].freeze
  TOKEN_CODES = [102, 190].freeze
  # Account-level permission errors come without a subcode; with one, Meta refuses this recipient.
  PERMISSION_CODES = [10, *200..299].freeze
  COMMENT_GONE_CODE = 100
  # Raised before the request leaves: nothing reached Meta.
  NOT_SENT_ERRORS = [Errno::ECONNREFUSED, Errno::EHOSTUNREACH, Errno::ENETUNREACH, SocketError, Net::OpenTimeout,
                     OpenSSL::SSL::SSLError].freeze
  # Raised after the request may have left: Meta may have accepted it, so it is never repeated.
  UNCERTAIN_ERRORS = [Timeout::Error, SystemCallError, EOFError, IOError].freeze

  private

  # Instagram comment conversations reply through the Comments API (public) or the messages
  # endpoint with the comment as the recipient (private), never through the DM flow.
  def perform_reply
    return send_comment_reply if message.conversation.instagram_comment?

    super
  end

  # Only an explicit destination and target are used; never the latest comment.
  def send_comment_reply
    destino = message.content_attributes['i3m_destino']
    comment_id = message.content_attributes['i3m_comentario']
    return unless comment_reply_valid?(destino, comment_id)

    destino == 'privada' ? send_private_comment_reply(comment_id) : send_public_comment_reply(comment_id)
  end

  def comment_reply_valid?(destino, comment_id)
    if DESTINOS.exclude?(destino) || !comment_id.is_a?(String) || comment_id.blank?
      fail_comment_reply('i3m:destino_em_falta')
    elsif message.conversation.instagram_comment_target(comment_id).blank?
      fail_comment_reply('i3m:alvo_invalido')
    elsif message.content.blank? || message.attachments.any?
      # The Comments API only accepts text. Fail explicitly instead of publishing the text
      # and silently dropping the attachments.
      mark_comment_reply_unsupported
    else
      return true
    end
    false
  end

  def send_public_comment_reply(comment_id)
    return unless comment_sendable?(comment_id)

    response = post_comment_reply("#{channel.base_uri}/#{comment_id}/replies", { message: message.outgoing_content })
    handle_comment_response(response, comment_id, 'id')
  end

  # One private reply per comment: the claim is committed before the state read and the POST.
  def send_private_comment_reply(comment_id)
    case CrmwareInstagramPrivateReply.claim!(message, comment_id)
    when :busy then return
    when :taken then return fail_comment_reply('i3m:privada_ja_enviada')
    end

    @claim = CrmwareInstagramPrivateReply.for_message(message, comment_id)
    return unless comment_sendable?(comment_id)

    response = post_comment_reply("#{channel.base_uri}/#{channel.instagram_id.presence || 'me'}/messages",
                                  { recipient: { comment_id: comment_id }, message: { text: message.outgoing_content } })
    handle_comment_response(response, comment_id, 'message_id')
  end

  # The state is read before every send. Unknown defers the send; hidden or removed fails it.
  def comment_sendable?(comment_id)
    state = Instagram::CommentState.new(channel, comment_id).read
    case state.estado
    when 'escondido' then fail_comment_reply('i3m:comentario_escondido', release: true)
    when 'apagado' then fail_comment_reply('i3m:comentario_removido', release: true)
    when 'indisponivel' then defer_comment_reply('comment state unavailable')
    else return private_reply_in_window?(state)
    end
    false
  end

  def private_reply_in_window?(state)
    return true unless @claim

    defer_comment_reply('comment creation time unknown') if state.criado_em.blank?
    return true if state.criado_em > PRIVATE_REPLY_WINDOW.ago

    fail_comment_reply('i3m:fora_do_prazo', release: true)
    false
  end

  def post_comment_reply(url, body)
    HTTParty.post(url, query: { access_token: channel.access_token }, body: body, timeout: 10)
  rescue *NOT_SENT_ERRORS => e
    defer_comment_reply("transport #{e.class}")
  rescue *UNCERTAIN_ERRORS => e
    Rails.logger.warn("Instagram comment reply uncertain: #{e.class} : message ##{message.id}")
    @claim&.update!(estado: 'incerta')
    nil
  end

  def handle_comment_response(response, comment_id, id_key)
    # HTTParty::Response#nil? is true for an empty body, so test the object itself.
    return unless response

    parsed = parsed_comment_response(response)
    external_id = accepted_id(response, parsed, id_key)
    return comment_reply_accepted(external_id) if external_id
    return defer_comment_reply('rate limited, http 429') if response.code.to_i == 429

    code = refusal_code(response, parsed)
    code ? handle_comment_refusal(code, comment_id, refusal_subcode(response)) : comment_reply_uncertain(response)
  end

  # Only a 4xx with a Meta error code proves the request was refused. A 2xx without an id, a 5xx
  # or an unreadable answer may hide an accepted reply.
  def refusal_code(response, parsed)
    return if response.success? || response.code.to_i >= 500 || !parsed.is_a?(Hash) || !parsed['error'].is_a?(Hash)

    code = parsed.dig('error', 'code')
    code if code.is_a?(Integer)
  end

  def refusal_subcode(response)
    parsed = parsed_comment_response(response)
    parsed.dig('error', 'error_subcode') if parsed.is_a?(Hash) && parsed['error'].is_a?(Hash)
  end

  def accepted_id(response, parsed, id_key)
    return unless response.success? && parsed.is_a?(Hash) && parsed['error'].blank?

    parsed[id_key] if parsed[id_key].is_a?(String) && parsed[id_key].present?
  end

  def parsed_comment_response(response)
    response.parsed_response
  rescue JSON::ParserError
    nil
  end

  def comment_reply_accepted(external_id)
    @claim&.update!(estado: 'enviada')
    message.update!(source_id: external_id)
  end

  # A 5xx, an unreadable answer or a 2xx without an id: Meta may have accepted it. The message stays
  # without source_id for the reconciliation and is never sent again.
  def comment_reply_uncertain(response)
    Rails.logger.warn("Instagram comment reply uncertain: http #{response.code.to_i} : message ##{message.id}")
    @claim&.update!(estado: 'incerta')
  end

  def handle_comment_refusal(code, comment_id, subcode)
    channel.authorization_error! if code == 190
    return defer_comment_reply("refused before acceptance, error_code #{code}") if not_accepted_code?(code, subcode)
    return confirm_comment_gone(comment_id) if code == COMMENT_GONE_CODE

    refuse_comment_reply(code)
  end

  def not_accepted_code?(code, subcode)
    RATE_LIMIT_CODES.include?(code) || TOKEN_CODES.include?(code) || (PERMISSION_CODES.include?(code) && subcode.blank?)
  end

  # A 100 alone proves nothing: only a read that no longer finds the comment, or finds it hidden, does.
  def confirm_comment_gone(comment_id)
    case Instagram::CommentState.new(channel, comment_id).read.estado
    when 'apagado' then fail_comment_reply('i3m:comentario_removido', release: true)
    when 'escondido' then fail_comment_reply('i3m:comentario_escondido', release: true)
    when 'indisponivel' then defer_comment_reply('comment state unavailable after error_code 100')
    else refuse_comment_reply(COMMENT_GONE_CODE)
    end
  end

  def refuse_comment_reply(code)
    Rails.logger.error("Instagram comment reply refused: error_code #{code} : message ##{message.id}")
    @claim&.update!(estado: 'recusada')
    fail_comment_reply("i3m:recusa:#{code}")
  end

  def defer_comment_reply(reason)
    Rails.logger.warn("Instagram comment reply deferred: #{reason} : message ##{message.id}")
    @claim&.update!(estado: 'adiada')
    raise Deferred, "Instagram comment reply deferred for message ##{message.id}"
  end

  def fail_comment_reply(error, release: false)
    @claim&.destroy! if release
    Messages::StatusUpdateService.new(message, 'failed', error).perform
  end

  def mark_comment_reply_unsupported
    Messages::StatusUpdateService.new(
      message, 'failed', 'Instagram comment replies support text only; attachments are not supported.'
    ).perform
  end

  def channel_class
    Channel::Instagram
  end

  # Deliver a message with the given payload.
  # https://developers.facebook.com/docs/instagram-platform/instagram-api-with-instagram-login/messaging-api
  def send_message(message_content)
    access_token = channel.access_token
    query = { access_token: access_token }
    instagram_id = channel.instagram_id.presence || 'me'

    response = HTTParty.post(
      "#{channel.base_uri}/#{instagram_id}/messages",
      body: message_content,
      query: query
    )

    process_response(response, message_content)
  end

  def merge_human_agent_tag(params)
    global_config = GlobalConfig.get('ENABLE_INSTAGRAM_CHANNEL_HUMAN_AGENT')

    return params unless global_config['ENABLE_INSTAGRAM_CHANNEL_HUMAN_AGENT'] && human_agent_tag_applicable?

    params[:messaging_type] = 'MESSAGE_TAG'
    params[:tag] = 'HUMAN_AGENT'
    params
  end
end
