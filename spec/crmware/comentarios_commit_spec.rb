require 'rails_helper'

# CrmWare (i3m #73): the attempt claim must be committed before the POST, so that a worker that dies
# mid-request still leaves the comment (private) or the message (public) claimed. Another connection
# can only see a committed row, so this spec runs outside the test transaction.
RSpec.describe Instagram::CommentReplyService do # rubocop:disable RSpec/SpecFilePathFormat -- CrmWare specs live in spec/crmware/
  self.use_transactional_tests = false

  let(:account) { create(:account) }
  let(:channel) { create(:channel_instagram, account: account, instagram_id: 'ig-conta-commit') }
  let(:inbox) { channel.inbox }
  let(:graph) { 'https://graph.instagram.com/v22.0' }
  let(:json_headers) { { 'Content-Type' => 'application/json' } }
  let(:conversation) do
    contact = create(:contact, account: account)
    contact_inbox = create(:contact_inbox, contact: contact, inbox: inbox, source_id: 'igsid-commit')
    create(:conversation, account: account, inbox: inbox, contact: contact, contact_inbox: contact_inbox,
                          additional_attributes: { type: 'instagram_comment', instagram_media_id: 'media-1' })
  end

  before do
    create(:message, account: account, inbox: inbox, conversation: conversation, message_type: :incoming, source_id: 'comment-1',
                     content_attributes: { type: 'instagram_comment', instagram_comment_id: 'comment-1', instagram_media_id: 'media-1' })
    stub_request(:get, "#{graph}/comment-1").with(query: hash_including(fields: 'hidden,timestamp'))
                                            .to_return(status: 200, headers: json_headers,
                                                       body: { id: 'comment-1', hidden: false, timestamp: 1.hour.ago.utc.iso8601 }.to_json)
  end

  after do
    CrmwareInstagramPrivateReply.where(inbox_id: inbox.id).delete_all
    CrmwareInstagramPublicReply.where(inbox_id: inbox.id).delete_all
    users = account.users.to_a
    perform_enqueued_jobs(only: ActiveRecord::DestroyAssociationAsyncJob) do
      account.conversations.destroy_all
      account.contacts.destroy_all
      account.inboxes.destroy_all
      account.destroy!
      users.each(&:destroy!)
    end
  end

  def committed_estado(model, message)
    Thread.new { ActiveRecord::Base.connection_pool.with_connection { model.find_by(message_id: message.id)&.estado } }.value
  end

  {
    'privada' => [CrmwareInstagramPrivateReply, %r{/ig-conta-commit/messages\?}, { recipient_id: 'igsid-commit', message_id: 'mid-1' }],
    'publica' => [CrmwareInstagramPublicReply, %r{/comment-1/replies\?}, { id: 'reply-1' }]
  }.each do |destino, (model, url, answer)|
    it "commits the #{destino} claim before the POST leaves" do
      message = create(:message, account: account, inbox: inbox, conversation: conversation, message_type: :outgoing,
                                 content: 'Resposta', content_attributes: { i3m_destino: destino, i3m_comentario: 'comment-1' })
      seen = nil
      stub_request(:post, url).to_return do
        seen = committed_estado(model, message)
        { status: 200, headers: json_headers, body: answer.to_json }
      end

      Instagram::SendOnInstagramService.new(message: message).perform

      expect(seen).to eq('em_curso')
      expect(message.reload.source_id).to eq(answer[:message_id] || answer[:id])
    end
  end
end
