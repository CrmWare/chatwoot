require 'rails_helper'

# CrmWare (i3m #73): a reply in a comment conversation goes only to the explicit target
# (`i3m_comentario`, an incoming comment of the conversation) with an explicit destination
# (`i3m_destino`). The PR this spec came from fell back to the latest comment; the fork never does.
describe Instagram::SendOnInstagramService do
  let!(:account) { create(:account) }
  let!(:channel) { create(:channel_instagram, account: account) }
  let!(:inbox) { create(:inbox, channel: channel, account: account, greeting_enabled: false) }
  let!(:contact) { create(:contact, account: account) }
  let!(:contact_inbox) { create(:contact_inbox, contact: contact, inbox: inbox) }
  let!(:conversation) do
    create(:conversation, account: account, inbox: inbox, contact: contact, contact_inbox: contact_inbox,
                          additional_attributes: { type: 'instagram_comment', instagram_media_id: 'media-1' })
  end
  let(:api_response) { instance_double(HTTParty::Response, success?: true, parsed_response: { 'id' => 'reply-1' }) }
  let(:visible_state) do
    instance_double(HTTParty::Response, success?: true,
                                        parsed_response: { 'id' => 'comment', 'hidden' => false, 'timestamp' => 1.hour.ago.utc.iso8601 })
  end

  before do
    allow(HTTParty).to receive(:post).and_return(api_response)
    allow(HTTParty).to receive(:get).and_return(visible_state)
  end

  def incoming_comment(comment_id, attributes = {})
    create(:message, { account: account, inbox: inbox, conversation: conversation, message_type: :incoming,
                       source_id: comment_id, content: 'A public comment',
                       content_attributes: { type: 'instagram_comment', instagram_comment_id: comment_id,
                                             instagram_media_id: 'media-1' } }.merge(attributes))
  end

  def targeting(comment_id, extra = {})
    { i3m_destino: 'publica', i3m_comentario: comment_id }.merge(extra)
  end

  def outgoing_reply(attributes = {})
    create(:message, { account: account, inbox: inbox, conversation: conversation,
                       message_type: :outgoing, content: 'A public reply' }.merge(attributes))
  end

  def deliver(message)
    described_class.new(message: message).perform
  end

  def expect_target(message, comment_id)
    target = conversation.messages.find_by!(source_id: comment_id)
    expect(message.reload.content_attributes).to include('in_reply_to' => target.id, 'in_reply_to_external_id' => comment_id)
    deliver(message)
    expect(HTTParty).to have_received(:post)
      .with("https://graph.instagram.com/v22.0/#{comment_id}/replies", hash_including(body: { message: message.outgoing_content })).once
  end

  def expect_rejected(message, error)
    deliver(message)
    expect(message.reload.status).to eq('failed')
    expect(message.external_error).to eq(error)
    expect(HTTParty).not_to have_received(:post).with(a_string_ending_with('/replies'), anything)
    expect(HTTParty).not_to have_received(:post).with(a_string_ending_with('/messages'), anything)
    expect(HTTParty).not_to have_received(:get)
  end

  describe 'binding a reply to its explicit target' do
    it 'binds the explicit target as the quoted comment' do
      incoming_comment('comment-a')
      expect_target(outgoing_reply(content_attributes: targeting('comment-a')), 'comment-a')
    end

    it 'honors an explicit older comment after another comment has arrived' do
      incoming_comment('comment-a', created_at: 2.minutes.ago)
      incoming_comment('comment-b', created_at: 1.minute.ago)

      expect_target(outgoing_reply(content_attributes: targeting('comment-a')), 'comment-a')
    end

    it 'preserves the selected comment through the API message builder' do
      incoming_comment('comment-a', created_at: 2.minutes.ago)
      incoming_comment('comment-b', created_at: 1.minute.ago)
      user = create(:user, account: account)
      params = ActionController::Parameters.new(content: 'A selected public reply', message_type: 'outgoing',
                                                content_attributes: targeting('comment-a'))

      expect_target(Messages::MessageBuilder.new(user, conversation, params).perform, 'comment-a')
    end

    it 'preserves a bot or script selection passed to the message builder as a Hash' do
      incoming_comment('comment-a', created_at: 2.minutes.ago)
      incoming_comment('comment-b', created_at: 1.minute.ago)
      user = create(:user, account: account)
      params = { content: 'A selected public reply', message_type: 'outgoing', content_attributes: targeting('comment-a') }

      expect_target(Messages::MessageBuilder.new(user, conversation, params).perform, 'comment-a')
    end

    it 'preserves a selection in a Hash with string content attribute keys' do
      incoming_comment('comment-a')
      user = create(:user, account: account)
      params = { content: 'A selected public reply', content_attributes: { 'i3m_destino' => 'publica', 'i3m_comentario' => 'comment-a' } }

      expect_target(Messages::MessageBuilder.new(user, conversation, params).perform, 'comment-a')
    end

    it 'takes the target from i3m_comentario, not from a supplied quote or comment identifier' do
      older = incoming_comment('comment-a', created_at: 2.minutes.ago)
      incoming_comment('comment-b', created_at: 1.minute.ago)

      reply = outgoing_reply(content_attributes: targeting('comment-b', in_reply_to: older.id, instagram_comment_id: 'comment-a'))

      expect_target(reply, 'comment-b')
    end

    it 'keeps the bound target when another comment arrives before delivery' do
      incoming_comment('comment-a')
      reply = outgoing_reply(content_attributes: targeting('comment-a'))
      incoming_comment('comment-b', created_at: reply.created_at + 1.second)

      expect_target(reply, 'comment-a')
    end

    it 'does not change the bound comment when the reply content is edited' do
      incoming_comment('comment-a')
      reply = outgoing_reply(content_attributes: targeting('comment-a'))
      incoming_comment('comment-b')
      reply.update!(content: 'An edited public reply')

      expect_target(reply, 'comment-a')
    end

    it 'never uses the newest prior comment when there is no explicit target' do
      incoming_comment('comment-a', created_at: 2.minutes.ago)
      incoming_comment('comment-b', created_at: 1.minute.ago)
      reply = outgoing_reply

      expect(reply.content_attributes['in_reply_to']).to be_nil
      expect_rejected(reply, 'i3m:destino_em_falta')
    end

    it 'never uses a quoted comment without i3m_comentario' do
      comment = incoming_comment('comment-a')

      expect_rejected(outgoing_reply(content_attributes: { i3m_destino: 'publica', in_reply_to: comment.id }), 'i3m:destino_em_falta')
    end

    it 'refuses an unknown destination' do
      incoming_comment('comment-a')

      expect_rejected(outgoing_reply(content_attributes: targeting('comment-a', i3m_destino: 'mural')), 'i3m:destino_em_falta')
    end

    [[], {}, false, 42].each do |invalid_id|
      it "refuses a target of the wrong type without falling back: #{invalid_id.inspect}" do
        incoming_comment('comment-a')

        expect_rejected(outgoing_reply(content_attributes: targeting(invalid_id)), 'i3m:destino_em_falta')
      end
    end

    it 'refuses an unknown target' do
      incoming_comment('comment-a')

      expect_rejected(outgoing_reply(content_attributes: targeting('missing-comment')), 'i3m:alvo_invalido')
    end

    it 'refuses a target from a different conversation in the same inbox' do
      other_conversation = create(:conversation, account: account, inbox: inbox, contact: contact, contact_inbox: contact_inbox,
                                                 additional_attributes: { type: 'instagram_comment', instagram_media_id: 'media-1' })
      incoming_comment('foreign-comment', conversation: other_conversation)
      incoming_comment('comment-a')

      expect_rejected(outgoing_reply(content_attributes: targeting('foreign-comment')), 'i3m:alvo_invalido')
    end

    it 'refuses a target from another inbox' do
      other_channel = create(:channel_instagram, account: account)
      other_inbox = create(:inbox, channel: other_channel, account: account)
      other_contact_inbox = create(:contact_inbox, contact: contact, inbox: other_inbox)
      other_conversation = create(:conversation, account: account, inbox: other_inbox, contact: contact,
                                                 contact_inbox: other_contact_inbox)
      incoming_comment('foreign-comment', inbox: other_inbox, conversation: other_conversation)

      expect_rejected(outgoing_reply(content_attributes: targeting('foreign-comment')), 'i3m:alvo_invalido')
    end

    it 'refuses a private note as a target' do
      incoming_comment('private-comment', private: true)

      expect_rejected(outgoing_reply(content_attributes: targeting('private-comment')), 'i3m:alvo_invalido')
    end

    it 'refuses an outgoing message as a target' do
      incoming_comment('comment-a')
      outgoing_reply(source_id: 'own-reply', content_attributes: { type: 'instagram_comment', instagram_comment_id: 'own-reply',
                                                                   instagram_media_id: 'media-1' })

      expect_rejected(outgoing_reply(content_attributes: targeting('own-reply')), 'i3m:alvo_invalido')
    end

    it 'refuses a comment belonging to a different media' do
      incoming_comment('comment-a', content_attributes: { type: 'instagram_comment', instagram_comment_id: 'comment-a',
                                                          instagram_media_id: 'media-2' })

      expect_rejected(outgoing_reply(content_attributes: targeting('comment-a')), 'i3m:alvo_invalido')
    end

    it 'refuses an incoming message without a comment identifier' do
      incoming_comment('comment-a', content_attributes: { type: 'instagram_comment', instagram_media_id: 'media-1' })

      expect_rejected(outgoing_reply(content_attributes: targeting('comment-a')), 'i3m:alvo_invalido')
    end

    it 'refuses a DM in a legacy mixed conversation as a target' do
      incoming_comment('comment-a')
      incoming_comment('dm-message', content_attributes: { in_reply_to_external_id: 'parent-dm' })

      expect_rejected(outgoing_reply(content_attributes: targeting('dm-message')), 'i3m:alvo_invalido')
    end

    it 'refuses a corrupted target written without callbacks' do
      incoming_comment('comment-a')
      reply = outgoing_reply(content_attributes: targeting('comment-a'))
      reply.update_columns(content_attributes: reply.content_attributes.merge('i3m_comentario' => 'unknown-comment')) # rubocop:disable Rails/SkipsModelValidations

      expect_rejected(reply.reload, 'i3m:alvo_invalido')
    end

    it 'does not publish a second reply when delivery runs again after success' do
      incoming_comment('comment-a')
      reply = outgoing_reply(content_attributes: targeting('comment-a'))

      deliver(reply)
      deliver(reply.reload)

      expect(reply.reload.source_id).to eq('reply-1')
      expect(HTTParty).to have_received(:post).once
    end
  end

  describe 'public reply delivery failures' do
    before { incoming_comment('comment-a') }

    it 'records a Meta refusal on the outgoing message with its code only' do
      response = instance_double(HTTParty::Response, success?: false, code: 400,
                                                     parsed_response: { 'error' => { 'message' => 'Invalid comment', 'code' => 100 } })
      allow(HTTParty).to receive(:post).and_return(response)
      reply = outgoing_reply(content_attributes: targeting('comment-a'))

      deliver(reply)

      expect(reply.reload.status).to eq('failed')
      expect(reply.external_error).to eq('i3m:recusa:100')
      expect(reply.source_id).to be_blank
    end

    # The request reached Meta and may have been accepted: never failed, never repeated.
    [nil, [], 'invalid response', {}, { 'id' => '' }, { 'error' => [] }, { 'error' => 'invalid error' }].each do |payload|
      it "leaves an unreadable successful response uncertain: #{payload.inspect}" do
        allow(HTTParty).to receive(:post).and_return(instance_double(HTTParty::Response, success?: true, code: 200, parsed_response: payload))
        reply = outgoing_reply(content_attributes: targeting('comment-a'))

        deliver(reply)

        expect(reply.reload.status).to eq('sent')
        expect(reply.external_error).to be_nil
        expect(reply.source_id).to be_blank
      end
    end

    it 'leaves a timeout uncertain without sending another request or exposing its exception text' do
      allow(HTTParty).to receive(:post).and_raise(Net::ReadTimeout, 'sensitive access_token=do-not-expose')
      reply = outgoing_reply(content_attributes: targeting('comment-a'))

      expect { deliver(reply) }.not_to raise_error

      expect(reply.reload.status).to eq('sent')
      expect(reply.external_error).to be_nil
      expect(reply.source_id).to be_blank
      expect(HTTParty).to have_received(:post).once
    end
  end

  describe 'direct-message isolation' do
    it 'keeps ordinary Instagram replies on the messaging endpoint' do
      conversation.update!(additional_attributes: {})
      response = instance_double(HTTParty::Response, success?: true, parsed_response: { 'message_id' => 'dm-1' })
      allow(HTTParty).to receive(:post).and_return(response)
      reply = outgoing_reply

      deliver(reply)

      expect(reply.reload.source_id).to eq('dm-1')
      expect(reply.content_attributes['in_reply_to']).to be_blank
      expect(HTTParty).to have_received(:post).with(a_string_ending_with('/messages'), anything)
      expect(HTTParty).not_to have_received(:post).with(a_string_ending_with('/replies'), anything)
    end
  end
end
