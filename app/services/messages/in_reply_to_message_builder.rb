class Messages::InReplyToMessageBuilder
  pattr_initialize [:message!, :in_reply_to!, :in_reply_to_external_id!]

  delegate :conversation, to: :message

  def perform
    return set_instagram_comment_target if instagram_comment_reply?

    set_in_reply_to_attribute if @in_reply_to.present? || @in_reply_to_external_id.present?
  end

  private

  def instagram_comment_reply?
    message.new_record? && !message.private? && message.source_id.blank? &&
      (message.outgoing? || message.template?) && conversation.instagram_comment?
  end

  # CrmWare (i3m #73): the quoted comment is the explicit target (`i3m_comentario`) when it is valid,
  # and nothing otherwise; never the latest comment. The send refuses a missing or invalid target.
  def set_instagram_comment_target
    target = conversation.instagram_comment_target(message.content_attributes['i3m_comentario'])
    message.content_attributes[:in_reply_to] = target&.id
    message.content_attributes[:in_reply_to_external_id] = target&.source_id
  end

  def set_in_reply_to_attribute
    @message.content_attributes[:in_reply_to_external_id] = in_reply_to_external_id
    @message.content_attributes[:in_reply_to] = in_reply_to_message.try(:id)
  end

  # Incoming messages keep the provider's id when the quoted message lives in another conversation.
  # Outgoing messages drop it, because senders forward it to the provider as reply context.
  def in_reply_to_external_id
    return in_reply_to_message&.source_id || @in_reply_to_external_id if @message.incoming?

    in_reply_to_message.try(:source_id)
  end

  def in_reply_to_message
    return conversation.messages.find_by(id: @in_reply_to) if @in_reply_to.present?

    return conversation.messages.find_by(source_id: @in_reply_to_external_id) if @in_reply_to_external_id

    nil
  end
end
