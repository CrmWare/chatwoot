class Messages::Instagram::CommentBuilder
  # CrmWare (i3m #73): `details` carries what was read from Meta before the lock (the creation time of
  # the comment, the caption and the link of the post). `echo_conversation` is set for a comment of
  # the connected account: it is recorded as an outgoing echo in the conversation of its parent.
  def initialize(comment, inbox, details: {}, echo_conversation: nil)
    @comment = comment.with_indifferent_access
    @inbox = inbox
    @details = details
    @echo_conversation = echo_conversation
  end

  def perform
    return if @inbox.channel.reauthorization_required?

    # Serialize deduplication and conversation creation for this contact/inbox.
    lock_target.with_lock do
      next if message_already_exists?

      conversation.messages.create!(message_params)
    end
  rescue StandardError => e
    # The exception message can carry row values; log the class only.
    Rails.logger.error("Instagram comment import failed: #{e.class} : inbox #{@inbox.id}")
  end

  private

  def lock_target
    @echo_conversation ? @echo_conversation.contact_inbox : contact_inbox
  end

  def contact
    @contact ||= contact_inbox&.contact
  end

  def contact_inbox
    @contact_inbox ||= @inbox.contact_inboxes.find_by(source_id: commenter_id)
  end

  def conversation
    @conversation ||= @echo_conversation || find_open_conversation || build_conversation
  end

  # Group all comments from the same media + contact into a single conversation,
  # keeping comment threads separate from direct-message conversations.
  # additional_attributes is a `json` column, so we match in Ruby instead of
  # relying on the Postgres `->>` operator (unreliable here).
  def find_open_conversation
    @inbox.conversations
          .where(contact_id: contact.id)
          .where.not(status: :resolved)
          .order(created_at: :desc)
          .find { |conv| conv.additional_attributes['instagram_media_id'] == media_id }
  end

  def build_conversation
    Conversation.create!(
      account_id: @inbox.account_id,
      inbox_id: @inbox.id,
      contact_id: contact.id,
      contact_inbox_id: contact_inbox.id,
      additional_attributes: {
        'type' => 'instagram_comment',
        'instagram_media_id' => media_id
      }
    )
  end

  def message_params
    return echo_message_params if @echo_conversation

    {
      account_id: @inbox.account_id,
      inbox_id: @inbox.id,
      message_type: :incoming,
      status: :sent,
      source_id: comment_id,
      content: comment_text,
      sender: contact,
      content_attributes: comment_attributes
    }
  end

  def echo_message_params
    {
      account_id: @inbox.account_id,
      inbox_id: @inbox.id,
      message_type: :outgoing,
      status: :delivered,
      source_id: comment_id,
      content: comment_text,
      sender: nil,
      content_attributes: comment_attributes.merge(external_echo: true)
    }
  end

  def comment_attributes
    {
      type: 'instagram_comment',
      instagram_comment_id: comment_id,
      instagram_media_id: media_id,
      instagram_parent_comment_id: @comment[:parent_id],
      instagram_comment_created_at: @details[:created_at],
      instagram_media_caption: @details[:caption],
      instagram_media_permalink: @details[:permalink]
    }
  end

  def message_already_exists?
    @inbox.messages.exists?(source_id: comment_id)
  end

  def commenter_id
    @comment.dig(:from, :id).to_s
  end

  def comment_id
    @comment[:id]
  end

  def media_id
    @comment.dig(:media, :id)
  end

  def comment_text
    @comment[:text]
  end
end
