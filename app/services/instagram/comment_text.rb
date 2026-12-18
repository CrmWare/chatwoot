class Instagram::CommentText < Instagram::WebhooksBaseService
  class AuthorMissingError < StandardError; end

  attr_reader :comment

  def initialize(comment, channel)
    @comment = comment.with_indifferent_access
    super(channel)
  end

  def perform
    inbox_channel(@channel.instagram_id)
    return if @inbox.blank?

    if @inbox.channel.reauthorization_required?
      Rails.logger.info("Skipping comment; reauthorization required for inbox #{@inbox.id}")
      return
    end

    ensure_commenter!

    return report_missing_commenter if commenter_id.blank?
    return import_own_comment if own_comment?

    find_or_create_contact(commenter_user)
    return if @contact_inbox.blank?

    Messages::Instagram::CommentBuilder.new(@comment, @inbox, details: comment_details).perform
  end

  private

  def own_comment?
    commenter_id == @channel.instagram_id.to_s
  end

  # CrmWare (i3m #73): a comment of the connected account (the agent replying in the Instagram app)
  # goes to the conversation of its parent comment, never to a contact keyed on our own id. The bot's
  # replies are already recorded with the id Meta returned; without a known parent nothing is imported.
  def import_own_comment
    return if @inbox.messages.exists?(source_id: @comment[:id])

    parent = parent_comment_message
    return if parent.blank?
    return if claim_pending_public_reply(parent)

    Messages::Instagram::CommentBuilder.new(@comment, @inbox, details: comment_details, echo_conversation: parent.conversation).perform
  end

  def parent_comment_message
    return if @comment[:parent_id].blank?

    parent = @inbox.messages.incoming.find_by(source_id: @comment[:parent_id].to_s)
    return unless parent&.conversation&.instagram_comment?
    return unless parent.content_attributes['instagram_media_id'] == @comment.dig(:media, :id)

    parent
  end

  # The echo of a public reply sent from here whose id never came back (slow or lost answer): the
  # reply gets the id instead of a second, outgoing echo message.
  def claim_pending_public_reply(parent)
    parent.conversation.contact_inbox.with_lock do
      next true if @inbox.messages.exists?(source_id: @comment[:id])

      pending = pending_public_reply(parent)
      pending&.update!(source_id: @comment[:id].to_s)
      pending.present?
    end
  end

  # Only a sent reply whose POST left (attempt in flight or uncertain) can be the source of this echo.
  def pending_public_reply(parent)
    attempted = CrmwareInstagramPublicReply.where(inbox_id: @inbox.id, comment_id: parent.source_id, estado: %w[em_curso incerta])
                                           .select(:message_id)
    parent.conversation.messages.outgoing.sent.where(source_id: nil, id: attempted).reorder(:id).find do |reply|
      attributes = reply.content_attributes
      attributes['i3m_destino'] == 'publica' && attributes['i3m_comentario'] == parent.source_id &&
        reply.outgoing_content == @comment[:text]
    end
  end

  # Read before any lock: the creation time of the comment and the caption and link of the post.
  def comment_details
    state = Instagram::CommentState.new(@channel, @comment[:id], media_id: @comment.dig(:media, :id)).read
    media = @channel.comment_media(@comment.dig(:media, :id)) || {}
    {
      created_at: state.criado_em&.utc&.iso8601,
      caption: media['caption'],
      permalink: media['permalink']
    }
  end

  def commenter_id
    @comment.dig(:from, :id).to_s
  end

  # Meta documents `from.id` (Instagram-scoped ID) on comment notifications. If a payload
  # arrives without it, read the author from the comment itself instead of dropping the
  # event or keying the contact on a mutable username.
  # ref: https://developers.facebook.com/docs/instagram-platform/instagram-graph-api/reference/ig-comment
  def ensure_commenter!
    return if @comment.dig(:from, :id).present? || @comment[:id].blank?

    author = fetch_comment_author
    @comment[:from] = author.with_indifferent_access if author.is_a?(Hash) && author['id'].present?
  end

  def fetch_comment_author
    response = HTTParty.get("#{@channel.base_uri}/#{@comment[:id]}",
                            query: { fields: 'from', access_token: @channel.access_token }, timeout: 10)
    parsed = response.parsed_response
    parsed['from'] if response.success? && parsed.is_a?(Hash)
  rescue StandardError => e
    Rails.logger.warn("Instagram comment author lookup failed: #{e.class} : inbox #{@inbox&.id}")
    nil
  end

  def report_missing_commenter
    error = AuthorMissingError.new("Instagram comment without author id : inbox #{@inbox.id}")
    ChatwootExceptionTracker.new(error, account: @inbox.account).capture_exception
  end

  # Build the user hash expected by WebhooksBaseService#find_or_create_contact.
  # The comments webhook already provides the commenter's username, so a Graph API
  # profile fetch is not required for the base flow.
  def commenter_user
    {
      'id' => commenter_id,
      'name' => @comment.dig(:from, :username).presence || "Unknown (IG: #{commenter_id})",
      'username' => @comment.dig(:from, :username)
    }.with_indifferent_access
  end
end
