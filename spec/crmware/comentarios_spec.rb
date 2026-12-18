require 'rails_helper'

# CrmWare (i3m #73): Instagram comments with an explicit destination, one private reply per comment
# and the comment state read from Meta. Every value below is fictitious.
RSpec.describe 'CrmWare Instagram comments', type: :request do
  let(:account) { create(:account) }
  let(:channel) { create(:channel_instagram, account: account, instagram_id: 'ig-conta-i3m') }
  let(:inbox) { channel.inbox }
  let(:agent) { create(:user, account: account, role: :agent) }
  let(:graph) { 'https://graph.instagram.com/v22.0' }
  let(:json_headers) { { 'Content-Type' => 'application/json' } }
  let(:caption) { 'Ref. IM1-26 T2 em Odivelas' }
  let(:permalink) { 'https://www.instagram.com/p/teste-1/' }

  before do
    create(:inbox_member, user: agent, inbox: inbox)
  end

  def meta_time(time)
    time.utc.strftime('%Y-%m-%dT%H:%M:%S%z')
  end

  def json_response(status, body)
    { status: status, body: body.to_json, headers: json_headers }
  end

  def meta_error(code, subcode: nil, message: 'Erro ficticio')
    { error: { message: message, type: 'IGApiException', code: code, error_subcode: subcode }.compact }
  end

  def state_request(comment_id)
    a_request(:get, "#{graph}/#{comment_id}").with(query: hash_including(fields: 'hidden,timestamp'))
  end

  def stub_state(comment_id, hidden: false, created_at: 1.hour.ago)
    stub_request(:get, "#{graph}/#{comment_id}").with(query: hash_including(fields: 'hidden,timestamp'))
                                                .to_return(json_response(200, { id: comment_id, hidden: hidden, timestamp: meta_time(created_at) }))
  end

  def stub_media(media_id = 'media-1')
    stub_request(:get, "#{graph}/#{media_id}").with(query: hash_including(fields: 'caption,permalink'))
                                              .to_return(json_response(200, { id: media_id, caption: caption, permalink: permalink }))
  end

  # The control read that tells a removed comment from a missing permission (100/33 means either).
  def stub_media_comments(media_id = 'media-1', readable: true)
    response = readable ? json_response(200, { data: [] }) : json_response(400, meta_error(100, subcode: 33))
    stub_request(:get, "#{graph}/#{media_id}/comments").with(query: hash_including({})).to_return(response)
  end

  def comment_entry(value)
    { id: channel.instagram_id, time: Time.current.to_i, changes: [{ field: 'comments', value: value }] }.with_indifferent_access
  end

  def receive_comment(id:, from_id: 'igsid-ana', username: 'ana_teste', **attrs)
    value = { from: { id: from_id, username: username }, media: { id: attrs.fetch(:media_id, 'media-1'), media_product_type: 'FEED' },
              id: id, text: attrs.fetch(:text, 'Qual o preço?') }
    value[:parent_id] = attrs[:parent_id] if attrs[:parent_id]
    Webhooks::InstagramEventsJob.perform_now([comment_entry(value)])
  end

  def comment_conversation(media_id = 'media-1', contact_source_id = 'igsid-ana')
    inbox.conversations.where(contact_inbox: inbox.contact_inboxes.find_by(source_id: contact_source_id))
         .find { |conversation| conversation.additional_attributes['instagram_media_id'] == media_id }
  end

  # An incoming comment already in the inbox, as the ingestion leaves it.
  def seeded_comment(comment_id = 'comment-1', from_id: 'igsid-ana', media_id: 'media-1')
    stub_state(comment_id)
    stub_media(media_id)
    with_instagram_comments_enabled { receive_comment(id: comment_id, from_id: from_id, media_id: media_id) }
    WebMock::RequestRegistry.instance.reset!
    inbox.messages.find_by!(source_id: comment_id)
  end

  def reply(conversation, content: 'Resposta ficticia', attrs: {})
    post "/api/v1/accounts/#{account.id}/conversations/#{conversation.display_id}/messages",
         params: { content: content, private: false, content_attributes: attrs },
         headers: agent.create_new_auth_token, as: :json
    expect(response).to have_http_status(:ok)
    conversation.messages.outgoing.reorder(:id).last
  end

  def deliver(message)
    SendReplyJob.perform_now(message.id)
    message.reload
  end

  def private_reply_url
    %r{\A#{Regexp.escape(graph)}/#{channel.instagram_id}/messages\?}
  end

  def replies_url(comment_id)
    %r{\A#{Regexp.escape(graph)}/#{comment_id}/replies\?}
  end

  def stub_private_reply(message_id = 'mid-privada-1')
    stub_request(:post, private_reply_url).to_return(json_response(200, { recipient_id: 'igsid-ana', message_id: message_id }))
  end

  def stub_public_reply(comment_id, reply_id = 'reply-publica-1')
    stub_request(:post, replies_url(comment_id)).to_return(json_response(200, { id: reply_id }))
  end

  def any_meta_post
    a_request(:post, /graph\.instagram\.com/)
  end

  describe 'ingestion' do
    it 'creates the contact, the comment conversation and the message with every field when the configuration is on' do
      stub_state('comment-1', created_at: Time.utc(2026, 12, 10, 9, 30))
      stub_media

      with_instagram_comments_enabled { receive_comment(id: 'comment-1', parent_id: nil) }

      contact_inbox = inbox.contact_inboxes.find_by!(source_id: 'igsid-ana')
      conversation = inbox.conversations.find_by!(contact_inbox: contact_inbox)
      message = conversation.messages.find_by!(source_id: 'comment-1')
      expect(conversation.additional_attributes).to include('type' => 'instagram_comment', 'instagram_media_id' => 'media-1')
      expect(message).to have_attributes(message_type: 'incoming', content: 'Qual o preço?')
      expect(message.content_attributes).to include(
        'type' => 'instagram_comment',
        'instagram_comment_id' => 'comment-1',
        'instagram_media_id' => 'media-1',
        'instagram_parent_comment_id' => nil,
        'instagram_comment_created_at' => '2026-12-10T09:30:00Z',
        'instagram_media_caption' => caption,
        'instagram_media_permalink' => permalink
      )
    end

    it 'names a commenter without a username like a DM contact without a profile' do
      stub_state('comment-1')
      stub_media
      value = { from: { id: 'igsid-sem-nome' }, media: { id: 'media-1' }, id: 'comment-1', text: 'Olá' }

      with_instagram_comments_enabled { Webhooks::InstagramEventsJob.perform_now([comment_entry(value)]) }

      expect(inbox.contact_inboxes.find_by!(source_id: 'igsid-sem-nome').contact.name).to eq('Unknown (IG: igsid-sem-nome)')
    end

    it 'keeps the comment when the reads of its time and of the post fail' do
      stub_request(:get, %r{#{graph}/(comment-1|media-1)}).to_return(json_response(500, meta_error(2)))

      with_instagram_comments_enabled { receive_comment(id: 'comment-1') }

      message = inbox.messages.find_by!(source_id: 'comment-1')
      expect(message.content_attributes).to include('instagram_comment_created_at' => nil, 'instagram_media_caption' => nil,
                                                    'instagram_media_permalink' => nil)
    end

    it 'reads the caption and the link of a post once every 10 minutes' do
      allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
      %w[comment-1 comment-2 comment-3].each { |id| stub_state(id) }
      media = stub_media

      with_instagram_comments_enabled do
        receive_comment(id: 'comment-1')
        receive_comment(id: 'comment-2', from_id: 'igsid-rui')
        travel 11.minutes do
          receive_comment(id: 'comment-3', from_id: 'igsid-rui')
        end
      end

      expect(media).to have_been_made.twice
      expect(inbox.messages.find_by!(source_id: 'comment-2').content_attributes['instagram_media_caption']).to eq(caption)
    end

    it 'creates nothing and raises nothing when the configuration is off' do
      GlobalConfig.clear_cache

      expect { receive_comment(id: 'comment-1') }.not_to raise_error
      expect(inbox.contacts.count).to eq 0
      expect(inbox.conversations.count).to eq 0
      expect(inbox.messages.count).to eq 0
    end

    it 'puts a later DM from the same person in its own conversation' do
      seeded_comment
      dm = {
        id: channel.instagram_id, time: Time.current.to_i,
        messaging: [{ sender: { id: 'igsid-ana' }, recipient: { id: channel.instagram_id }, timestamp: Time.current.to_i,
                      message: { mid: 'mid-dm-1', text: 'Olá' } }]
      }.with_indifferent_access
      stub_request(:get, %r{#{graph}/igsid-ana}).to_return(json_response(200, { id: 'igsid-ana', username: 'ana_teste' }))

      Webhooks::InstagramEventsJob.perform_now([dm])

      dm_message = inbox.messages.find_by!(source_id: 'mid-dm-1')
      expect(dm_message.conversation.additional_attributes['type']).not_to eq('instagram_comment')
      expect(dm_message.conversation).not_to eq(comment_conversation)
      expect(comment_conversation.messages.count).to eq 1
    end

    it 'opens a new conversation for the same post after the comment conversation is resolved' do
      first = seeded_comment.conversation
      first.resolved!

      seeded_comment('comment-2')

      second = inbox.messages.find_by!(source_id: 'comment-2').conversation
      expect(second).not_to eq(first)
      expect(second.additional_attributes).to include('type' => 'instagram_comment', 'instagram_media_id' => 'media-1')
    end

    describe 'comments of the connected account' do
      it 'puts each reply made in the Instagram app in the conversation of its parent comment, as an outgoing echo' do
        ana = seeded_comment('comment-ana', from_id: 'igsid-ana')
        rui = seeded_comment('comment-rui', from_id: 'igsid-rui')
        %w[own-ana own-rui].each { |id| stub_state(id) }
        stub_media

        with_instagram_comments_enabled do
          receive_comment(id: 'own-ana', from_id: channel.instagram_id, username: 'consultor', text: 'Resposta à Ana', parent_id: 'comment-ana')
          receive_comment(id: 'own-rui', from_id: channel.instagram_id, username: 'consultor', text: 'Resposta ao Rui', parent_id: 'comment-rui')
        end

        own_ana = inbox.messages.find_by!(source_id: 'own-ana')
        own_rui = inbox.messages.find_by!(source_id: 'own-rui')
        expect(own_ana.conversation).to eq(ana.conversation)
        expect(own_rui.conversation).to eq(rui.conversation)
        expect(own_ana).to have_attributes(message_type: 'outgoing', content: 'Resposta à Ana', sender: nil)
        expect(own_ana.content_attributes).to include(
          'external_echo' => true, 'type' => 'instagram_comment', 'instagram_comment_id' => 'own-ana',
          'instagram_media_id' => 'media-1', 'instagram_parent_comment_id' => 'comment-ana',
          'instagram_media_caption' => caption, 'instagram_media_permalink' => permalink
        )
        expect(own_ana.content_attributes['instagram_comment_created_at']).to be_present
        expect(inbox.contact_inboxes.where(source_id: channel.instagram_id)).to be_empty
        expect(any_meta_post).not_to have_been_made
      end

      it 'imports nothing for its own comment whose id is a reply the bot already recorded' do
        conversation = seeded_comment.conversation
        stub_state('comment-1')
        stub_public_reply('comment-1', 'own-bot-1')
        bot_reply = deliver(reply(conversation, attrs: { i3m_destino: 'publica', i3m_comentario: 'comment-1' }))
        expect(bot_reply.source_id).to eq('own-bot-1')

        expect do
          with_instagram_comments_enabled do
            receive_comment(id: 'own-bot-1', from_id: channel.instagram_id, username: 'consultor', parent_id: 'comment-1')
          end
        end.not_to(change { inbox.messages.count })
      end

      it 'imports nothing for its own comment without a known parent' do
        seeded_comment
        stub_state('own-solto')
        stub_media

        expect do
          with_instagram_comments_enabled do
            receive_comment(id: 'own-solto', from_id: channel.instagram_id, username: 'consultor')
            receive_comment(id: 'own-outro', from_id: channel.instagram_id, username: 'consultor', parent_id: 'comment-desconhecido')
          end
        end.not_to(change { inbox.messages.count })
      end

      it 'delays its own comment webhook so the reply sent from here is recorded first' do
        own = { from: { id: channel.instagram_id, username: 'consultor' }, media: { id: 'media-1' }, id: 'own-1', parent_id: 'comment-1', text: 'Ok' }
        other = { from: { id: 'igsid-ana', username: 'ana_teste' }, media: { id: 'media-1' }, id: 'comment-2', text: 'Olá' }
        secret = 'crmware-test-secret'

        [[own, 2.seconds], [other, nil]].each do |value, wait|
          body = { object: 'instagram', entry: [{ id: channel.instagram_id, time: 1, changes: [{ field: 'comments', value: value }] }] }.to_json
          with_modified_env(INSTAGRAM_APP_SECRET: secret) do
            post '/webhooks/instagram', params: body,
                                        headers: { 'CONTENT_TYPE' => 'application/json',
                                                   'X-Hub-Signature-256' => "sha256=#{OpenSSL::HMAC.hexdigest('SHA256', secret, body)}" }
          end
          enqueued = ActiveJob::Base.queue_adapter.enqueued_jobs.reverse.find { |job| job[:job] == Webhooks::InstagramEventsJob }
          expect(enqueued[:at].present?).to eq(wait.present?)
          expect(enqueued[:at]).to be_within(1).of((Time.current + wait).to_f) if wait
        end
      end
    end
  end

  describe 'sending in a comment conversation' do
    let!(:comment) { seeded_comment }
    let(:conversation) { comment.conversation }

    it 'refuses a reply without i3m_destino and calls nobody, even with a comment in the conversation' do
      message = deliver(reply(conversation))

      expect(message).to have_attributes(status: 'failed', source_id: nil)
      expect(message.external_error).to eq('i3m:destino_em_falta')
      expect(any_meta_post).not_to have_been_made
      expect(state_request('comment-1')).not_to have_been_made
    end

    it 'refuses a reply with a destination but no target' do
      message = deliver(reply(conversation, attrs: { i3m_destino: 'publica' }))

      expect(message.external_error).to eq('i3m:destino_em_falta')
      expect(any_meta_post).not_to have_been_made
    end

    it 'refuses a target from another conversation' do
      other = seeded_comment('comment-outro', from_id: 'igsid-rui')

      message = deliver(reply(conversation, attrs: { i3m_destino: 'publica', i3m_comentario: other.source_id }))

      expect(message).to have_attributes(status: 'failed')
      expect(message.external_error).to eq('i3m:alvo_invalido')
      expect(any_meta_post).not_to have_been_made
    end

    it 'publishes a public reply to the explicit target' do
      stub_state('comment-1')
      public_reply = stub_public_reply('comment-1')

      message = deliver(reply(conversation, attrs: { i3m_destino: 'publica', i3m_comentario: 'comment-1' }))

      expect(public_reply).to have_been_made.once
      expect(message).to have_attributes(status: 'sent', source_id: 'reply-publica-1')
      expect(message.content_attributes['in_reply_to']).to eq(comment.id)
    end

    describe 'private reply' do
      def private_reply_attrs
        { i3m_destino: 'privada', i3m_comentario: 'comment-1' }
      end

      it 'goes to the messages endpoint with the comment as the recipient' do
        stub_state('comment-1')
        sent = stub_private_reply

        message = deliver(reply(conversation, content: 'Texto privado', attrs: private_reply_attrs))

        expect(sent.with(body: hash_including('recipient' => { 'comment_id' => 'comment-1' }))).to have_been_made.once
        expect(message).to have_attributes(status: 'sent', source_id: 'mid-privada-1')
        expect(CrmwareInstagramPrivateReply.find_by!(inbox_id: inbox.id, comment_id: 'comment-1'))
          .to have_attributes(message_id: message.id, estado: 'enviada')
      end

      it 'refuses a second private reply to the same comment from an agent, without a second POST' do
        stub_state('comment-1')
        stub_private_reply
        deliver(reply(conversation, attrs: private_reply_attrs))

        second = deliver(reply(conversation, attrs: private_reply_attrs))

        expect(second).to have_attributes(status: 'failed', source_id: nil)
        expect(second.external_error).to eq('i3m:privada_ja_enviada')
        expect(a_request(:post, private_reply_url)).to have_been_made.once
      end

      it 'does not POST again when the same message is retried after an uncertain attempt' do
        stub_state('comment-1')
        stub_request(:post, private_reply_url).to_raise(Net::ReadTimeout)
        message = deliver(reply(conversation, attrs: private_reply_attrs))
        expect(message).to have_attributes(status: 'sent', source_id: nil)
        message.update!(status: :failed)

        post "/api/v1/accounts/#{account.id}/conversations/#{conversation.display_id}/messages/#{message.id}/retry",
             headers: agent.create_new_auth_token, as: :json
        deliver(message)

        expect(a_request(:post, private_reply_url)).to have_been_made.once
        expect(message.reload.source_id).to be_nil
      end

      it 'makes one POST when a second job of the same message runs while the first is in flight' do
        stub_state('comment-1')
        message = reply(conversation, attrs: private_reply_attrs)
        stub_request(:post, private_reply_url).to_return do
          SendReplyJob.perform_now(message.id) if WebMock::RequestRegistry.instance.times_executed(a_request(:post, private_reply_url)) == 1
          json_response(200, { recipient_id: 'igsid-ana', message_id: 'mid-privada-1' })
        end

        deliver(message)

        expect(a_request(:post, private_reply_url)).to have_been_made.once
        expect(message.reload).to have_attributes(status: 'sent', source_id: 'mid-privada-1')
      end

      it 'refuses a private reply to a comment created 8 days ago, without a POST, and releases the claim' do
        stub_state('comment-1', created_at: 8.days.ago)

        message = deliver(reply(conversation, attrs: private_reply_attrs))

        expect(message.external_error).to eq('i3m:fora_do_prazo')
        expect(any_meta_post).not_to have_been_made
        expect(CrmwareInstagramPrivateReply.count).to eq 0
      end

      it 'records a Meta refusal with its code' do
        stub_state('comment-1')
        stub_request(:post, private_reply_url).to_return(json_response(400, meta_error(551)))

        message = deliver(reply(conversation, attrs: private_reply_attrs))

        expect(message).to have_attributes(status: 'failed', source_id: nil)
        expect(message.external_error).to eq('i3m:recusa:551')
        expect(CrmwareInstagramPrivateReply.find_by!(comment_id: 'comment-1').estado).to eq('recusada')
      end

      it 'refuses the hidden comment between the BDR read and the fork read, without a POST, and releases the claim' do
        stub_state('comment-1', hidden: true)

        message = deliver(reply(conversation, attrs: private_reply_attrs))

        expect(message.external_error).to eq('i3m:comentario_escondido')
        expect(any_meta_post).not_to have_been_made
        expect(CrmwareInstagramPrivateReply.count).to eq 0
      end

      it 'marks the comment removed when the POST answers 100 and a read no longer finds it' do
        stub_request(:get, "#{graph}/comment-1").with(query: hash_including(fields: 'hidden,timestamp'))
                                                .to_return(json_response(200, { id: 'comment-1', hidden: false, timestamp: meta_time(1.hour.ago) }))
                                                .then.to_return(json_response(400, meta_error(100, subcode: 33)))
        stub_request(:post, private_reply_url).to_return(json_response(400, meta_error(100)))
        stub_media_comments

        message = deliver(reply(conversation, attrs: private_reply_attrs))

        expect(message.external_error).to eq('i3m:comentario_removido')
        expect(CrmwareInstagramPrivateReply.count).to eq 0
      end

      it 'treats a 100 on a comment that still exists as a refusal, never as removed' do
        stub_state('comment-1')
        stub_request(:post, private_reply_url).to_return(json_response(400, meta_error(100)))

        message = deliver(reply(conversation, attrs: private_reply_attrs))

        expect(message.external_error).to eq('i3m:recusa:100')
      end

      {
        'a lost permission' => [400, 10],
        'an expired token' => [400, 190],
        'a rate limit' => [429, 4],
        'a transient unknown API error' => [400, 1],
        'a transient API service error' => [400, 2]
      }.each do |name, (status, code)|
        it "puts the job back in the queue after #{name}, without failing, and sends on the next run" do
          stub_state('comment-1')
          stub_request(:post, private_reply_url).to_return(json_response(status, meta_error(code)))
                                                .then.to_return(json_response(200, { recipient_id: 'igsid-ana', message_id: 'mid-privada-1' }))
          message = reply(conversation, attrs: private_reply_attrs)

          expect { deliver(message) }.to have_enqueued_job(SendReplyJob).with(message.id)
          expect(message).to have_attributes(status: 'sent', source_id: nil, external_error: nil)

          deliver(message)

          expect(message).to have_attributes(status: 'sent', source_id: 'mid-privada-1')
          expect(a_request(:post, private_reply_url)).to have_been_made.twice
        end
      end

      it 'records a recipient-level refusal with a subcode instead of retrying it' do
        stub_state('comment-1')
        stub_request(:post, private_reply_url).to_return(json_response(400, meta_error(10, subcode: 2_534_022)))
        message = reply(conversation, attrs: private_reply_attrs)

        expect { deliver(message) }.not_to have_enqueued_job(SendReplyJob)

        expect(message).to have_attributes(status: 'failed', external_error: 'i3m:recusa:10')
        expect(a_request(:post, private_reply_url)).to have_been_made.once
        expect(CrmwareInstagramPrivateReply.find_by!(comment_id: 'comment-1').estado).to eq('recusada')
      end

      it 'does not import the echo of a private reply it sent' do
        stub_state('comment-1')
        stub_private_reply('mid-privada-1')
        deliver(reply(conversation, attrs: private_reply_attrs))
        echo = {
          id: channel.instagram_id, time: Time.current.to_i,
          messaging: [{ sender: { id: channel.instagram_id }, recipient: { id: 'igsid-ana' }, timestamp: Time.current.to_i,
                        message: { mid: 'mid-privada-1', text: 'Resposta ficticia', is_echo: true } }]
        }.with_indifferent_access

        expect { Webhooks::InstagramEventsJob.perform_now([echo]) }
          .not_to(change { [inbox.messages.count, inbox.conversations.count] })
      end

      it 'puts the job back in the queue when the connection is refused before the request leaves' do
        stub_state('comment-1')
        stub_request(:post, private_reply_url).to_raise(Errno::ECONNREFUSED)
        message = reply(conversation, attrs: private_reply_attrs)

        expect { deliver(message) }.to have_enqueued_job(SendReplyJob).with(message.id)
        expect(message).to have_attributes(status: 'sent', external_error: nil)
      end

      it 'keeps retrying without a limit, with at most one hour between attempts' do
        stub_request(:get, "#{graph}/comment-1").with(query: hash_including(fields: 'hidden,timestamp')).to_return(json_response(503, {}))
        message = reply(conversation, attrs: private_reply_attrs)

        job = SendReplyJob.new(message.id)
        job.executions = 40
        expect { job.perform_now }.to have_enqueued_job(SendReplyJob).with(message.id)
        enqueued = ActiveJob::Base.queue_adapter.enqueued_jobs.last
        expect(Time.zone.at(enqueued[:at]) - Time.current).to be <= 1.hour.to_i + 1
        expect(any_meta_post).not_to have_been_made
      end

      {
        'a timeout after the request left' => ->(stub) { stub.to_raise(Net::ReadTimeout) },
        'a 5xx after the request left' => ->(stub) { stub.to_return(status: 502, body: '') }
      }.each do |name, outcome|
        it "never repeats a private reply after #{name}" do
          stub_state('comment-1')
          outcome.call(stub_request(:post, private_reply_url))
          message = reply(conversation, attrs: private_reply_attrs)

          expect { deliver(message) }.not_to have_enqueued_job(SendReplyJob)
          deliver(message)

          expect(message).to have_attributes(status: 'sent', source_id: nil, external_error: nil)
          expect(a_request(:post, private_reply_url)).to have_been_made.once
          expect(CrmwareInstagramPrivateReply.find_by!(comment_id: 'comment-1').estado).to eq('incerta')
        end
      end
    end

    it 'never repeats a public reply after a timeout' do
      stub_state('comment-1')
      stub_request(:post, replies_url('comment-1')).to_raise(Net::ReadTimeout)
      message = reply(conversation, attrs: { i3m_destino: 'publica', i3m_comentario: 'comment-1' })

      expect { deliver(message) }.not_to have_enqueued_job(SendReplyJob)

      expect(message).to have_attributes(status: 'sent', source_id: nil, external_error: nil)
      expect(a_request(:post, replies_url('comment-1'))).to have_been_made.once
    end

    it 'records the echo of an uncertain public reply on that reply instead of importing it' do
      stub_state('comment-1')
      stub_request(:post, replies_url('comment-1')).to_raise(Net::ReadTimeout)
      message = deliver(reply(conversation, content: 'Obrigado!', attrs: { i3m_destino: 'publica', i3m_comentario: 'comment-1' }))
      stub_state('own-eco-1')
      stub_media

      expect do
        with_instagram_comments_enabled do
          receive_comment(id: 'own-eco-1', from_id: channel.instagram_id, username: 'consultor', text: 'Obrigado!', parent_id: 'comment-1')
        end
      end.not_to(change { inbox.messages.count })

      expect(message.reload.source_id).to eq('own-eco-1')
    end

    it 'does not send while the comment state is unavailable' do
      stub_request(:get, "#{graph}/comment-1").with(query: hash_including(fields: 'hidden,timestamp')).to_return(json_response(500, meta_error(2)))
      message = reply(conversation, attrs: { i3m_destino: 'publica', i3m_comentario: 'comment-1' })

      expect { deliver(message) }.to have_enqueued_job(SendReplyJob).with(message.id)

      expect(message).to have_attributes(status: 'sent', external_error: nil)
      expect(any_meta_post).not_to have_been_made
    end

    it 'refuses a public reply to a removed comment' do
      stub_request(:get, "#{graph}/comment-1").with(query: hash_including(fields: 'hidden,timestamp'))
                                              .to_return(json_response(400, meta_error(100, subcode: 33)))
      stub_media_comments

      message = deliver(reply(conversation, attrs: { i3m_destino: 'publica', i3m_comentario: 'comment-1' }))

      expect(message.external_error).to eq('i3m:comentario_removido')
      expect(any_meta_post).not_to have_been_made
    end
  end

  describe 'review round (i3m #73)' do
    let!(:comment) { seeded_comment }
    let(:conversation) { comment.conversation }
    let(:public_attrs) { { i3m_destino: 'publica', i3m_comentario: 'comment-1' } }
    let(:private_attrs) { { i3m_destino: 'privada', i3m_comentario: 'comment-1' } }

    def deliver_twice(message)
      2.times { expect { deliver(message) }.not_to raise_error }
      message.reload
    end

    # C1: a TLS error can come after the server read the request; it never proves the reply stayed local.
    it 'never repeats a private reply after a TLS error' do
      stub_state('comment-1')
      stub_request(:post, private_reply_url).to_raise(OpenSSL::SSL::SSLError.new('SSL_read: unexpected eof while reading'))
      message = reply(conversation, attrs: private_attrs)

      expect { deliver(message) }.not_to have_enqueued_job(SendReplyJob)
      deliver(message)

      expect(a_request(:post, private_reply_url)).to have_been_made.once
      expect(message).to have_attributes(status: 'sent', source_id: nil, external_error: nil)
      expect(CrmwareInstagramPrivateReply.find_by!(comment_id: 'comment-1').estado).to eq('incerta')
    end

    it 'never repeats a public reply after a TLS error' do
      stub_state('comment-1')
      stub_request(:post, replies_url('comment-1')).to_raise(OpenSSL::SSL::SSLError.new('SSL_read: unexpected eof while reading'))
      message = reply(conversation, attrs: public_attrs)

      expect { deliver(message) }.not_to have_enqueued_job(SendReplyJob)
      deliver(message)

      expect(a_request(:post, replies_url('comment-1'))).to have_been_made.once
      expect(message).to have_attributes(status: 'sent', source_id: nil, external_error: nil)
    end

    # C1/I1: an exception that is in neither list must not reach Sidekiq, whose retry would POST again.
    { 'private' => :private_attrs, 'public' => :public_attrs }.each do |name, attrs|
      it "does not let an unexpected error after the POST escape or repeat a #{name} reply" do
        stub_state('comment-1')
        url = name == 'private' ? private_reply_url : replies_url('comment-1')
        stub_request(:post, url).to_raise(Net::HTTPBadResponse.new('wrong status line'))
        message = reply(conversation, attrs: send(attrs))

        deliver_twice(message)

        expect(a_request(:post, url)).to have_been_made.once
        expect(message).to have_attributes(status: 'sent', source_id: nil, external_error: nil)
      end
    end

    it 'does not POST a public reply again when the job runs again after an error raised once Meta accepted it' do
      stub_state('comment-1')
      stub_public_reply('comment-1', 'reply-aceite')
      message = reply(conversation, attrs: public_attrs)
      failed_once = false
      allow_any_instance_of(Message).to receive(:update!).and_wrap_original do |original, *args| # rubocop:disable RSpec/AnyInstance
        if !failed_once && args.first.is_a?(Hash) && args.first.key?(:source_id)
          failed_once = true
          raise ActiveRecord::ConnectionNotEstablished, 'lost'
        end
        original.call(*args)
      end

      deliver_twice(message)

      expect(a_request(:post, replies_url('comment-1'))).to have_been_made.once
    end

    it 'makes one public POST when a second job of the same message runs while the first is in flight' do
      stub_state('comment-1')
      message = reply(conversation, attrs: public_attrs)
      stub_request(:post, replies_url('comment-1')).to_return do
        first_call = WebMock::RequestRegistry.instance.times_executed(a_request(:post, replies_url('comment-1'))) == 1
        SendReplyJob.perform_now(message.id) if first_call
        json_response(200, { id: 'reply-publica-1' })
      end

      deliver(message)

      expect(a_request(:post, replies_url('comment-1'))).to have_been_made.once
      expect(message.reload.source_id).to eq('reply-publica-1')
    end

    it 'sends a deferred public reply on the next run' do
      stub_request(:get, "#{graph}/comment-1").with(query: hash_including(fields: 'hidden,timestamp'))
                                              .to_return(json_response(503, {}))
                                              .then.to_return(json_response(200, { id: 'comment-1', timestamp: meta_time(1.hour.ago) }))
      stub_public_reply('comment-1')
      message = reply(conversation, attrs: public_attrs)

      expect { deliver(message) }.to have_enqueued_job(SendReplyJob)
      deliver(message)

      expect(message).to have_attributes(status: 'sent', source_id: 'reply-publica-1')
    end

    it 'lets the agent retry a public reply Meta refused' do
      stub_state('comment-1')
      stub_request(:post, replies_url('comment-1')).to_return(json_response(400, meta_error(551)))
                                                   .then.to_return(json_response(200, { id: 'reply-publica-2' }))
      message = deliver(reply(conversation, attrs: public_attrs))
      expect(message.external_error).to eq('i3m:recusa:551')

      post "/api/v1/accounts/#{account.id}/conversations/#{conversation.display_id}/messages/#{message.id}/retry",
           headers: agent.create_new_auth_token, as: :json
      deliver(message)

      expect(message).to have_attributes(status: 'sent', source_id: 'reply-publica-2')
    end

    # I2: 100/33 also means a missing permission; without a working control read it is not a removal.
    it 'defers a send when the comment looks removed but the control read fails' do
      stub_request(:get, "#{graph}/comment-1").with(query: hash_including(fields: 'hidden,timestamp'))
                                              .to_return(json_response(400, meta_error(100, subcode: 33)))
      stub_media_comments(readable: false)
      message = reply(conversation, attrs: private_attrs)

      expect { deliver(message) }.to have_enqueued_job(SendReplyJob)

      expect(message).to have_attributes(status: 'sent', external_error: nil)
      expect(any_meta_post).not_to have_been_made
    end

    # M1: only a reply whose POST left and whose id never came back takes the echo's id.
    { 'failed' => ->(m) { m.update!(status: :failed, external_error: 'i3m:recusa:551') },
      'never attempted' => ->(_m) {} }.each do |name, setup|
      it "imports the agent's own comment instead of absorbing it into a #{name} reply with the same text" do
        message = reply(conversation, content: 'Obrigado!', attrs: public_attrs)
        setup.call(message)
        stub_state('own-1')
        stub_media

        with_instagram_comments_enabled do
          receive_comment(id: 'own-1', from_id: channel.instagram_id, username: 'consultor', text: 'Obrigado!', parent_id: 'comment-1')
        end

        expect(message.reload.source_id).to be_nil
        expect(inbox.messages.find_by!(source_id: 'own-1').content_attributes['external_echo']).to be true
      end
    end

    # M3: a private claim left `adiada` by a message that failed or is gone does not strand the comment.
    # N1: the existing claim row is read under FOR UPDATE, so a take-over and the owner's own retry
    # cannot both move it from `adiada` to `em_curso`.
    { CrmwareInstagramPrivateReply => :private_attrs, CrmwareInstagramPublicReply => :public_attrs }.each do |model, attrs|
      it "locks the existing #{model.table_name} row before reclaiming it" do
        message = reply(conversation, attrs: send(attrs))
        model.create!(inbox_id: inbox.id, comment_id: 'comment-1', message_id: message.id, estado: 'adiada')
        queries = []
        callback = ->(*, payload) { queries << payload[:sql] }

        ActiveSupport::Notifications.subscribed(callback, 'sql.active_record') { model.claim!(message, 'comment-1') }

        expect(queries.grep(/FROM "#{model.table_name}".*FOR UPDATE/m)).not_to be_empty
      end
    end

    # N2: an unexpected error before the POST proves nothing was sent; the reply is retried.
    it 'retries a reply when an unexpected error happens before the claim' do
      stub_state('comment-1')
      stub_private_reply
      message = reply(conversation, attrs: private_attrs)
      allow(CrmwareInstagramPrivateReply).to receive(:claim!).and_raise(ActiveRecord::ConnectionNotEstablished, 'lost')

      expect { deliver(message) }.to have_enqueued_job(SendReplyJob).with(message.id)

      expect(message).to have_attributes(status: 'sent', external_error: nil)
      expect(any_meta_post).not_to have_been_made
    end

    it 'retries a reply when an unexpected error happens between the claim and the POST' do
      stub_private_reply
      message = reply(conversation, attrs: private_attrs)
      allow(Instagram::CommentState).to receive(:new).and_raise(ActiveRecord::ConnectionNotEstablished, 'lost')

      expect { deliver(message) }.to have_enqueued_job(SendReplyJob).with(message.id)
      expect(CrmwareInstagramPrivateReply.find_by!(comment_id: 'comment-1').estado).to eq('adiada')
      expect(any_meta_post).not_to have_been_made

      allow(Instagram::CommentState).to receive(:new).and_call_original
      stub_state('comment-1')
      deliver(message)

      expect(message).to have_attributes(status: 'sent', source_id: 'mid-privada-1')
    end

    it 'lets another message take over a deferred private claim whose message failed' do
      first = reply(conversation, attrs: private_attrs)
      CrmwareInstagramPrivateReply.create!(inbox_id: inbox.id, comment_id: 'comment-1', message_id: first.id, estado: 'adiada')
      first.update!(status: :failed)
      stub_state('comment-1')
      stub_private_reply

      second = deliver(reply(conversation, attrs: private_attrs))

      expect(second).to have_attributes(status: 'sent', source_id: 'mid-privada-1')
      expect(CrmwareInstagramPrivateReply.find_by!(comment_id: 'comment-1').message_id).to eq(second.id)
    end

    # M4: the 7-day window still ends a private reply while the state stays unavailable.
    it 'ends a private reply past 7 days from the stored creation time while the state is unavailable' do
      comment.update!(content_attributes: comment.content_attributes.merge('instagram_comment_created_at' => 8.days.ago.utc.iso8601))
      stub_request(:get, "#{graph}/comment-1").with(query: hash_including(fields: 'hidden,timestamp')).to_return(json_response(503, {}))
      message = reply(conversation, attrs: private_attrs)

      expect { deliver(message) }.not_to have_enqueued_job(SendReplyJob)

      expect(message.external_error).to eq('i3m:fora_do_prazo')
      expect(CrmwareInstagramPrivateReply.count).to eq 0
    end
  end

  describe 'comment state' do
    let!(:comment) { seeded_comment }

    def read_state(comment_id = 'comment-1')
      get "/api/v1/accounts/#{account.id}/conversations/#{comment.conversation.display_id}/instagram_comments/#{comment_id}",
          headers: agent.create_new_auth_token, as: :json
    end

    it 'reads a visible comment with its creation time' do
      stub_state('comment-1', created_at: Time.utc(2026, 12, 10, 9, 30))

      read_state

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq('estado' => 'visivel', 'criado_em' => '2026-12-10T09:30:00Z')
    end

    it 'reads a hidden comment' do
      stub_state('comment-1', hidden: true)

      read_state

      expect(response.parsed_body['estado']).to eq('escondido')
    end

    it 'reads a removed comment after a 100 confirmed by a second read and a working control read' do
      stub_request(:get, "#{graph}/comment-1").with(query: hash_including(fields: 'hidden,timestamp'))
                                              .to_return(json_response(400, meta_error(100, subcode: 33)))
      stub_media_comments

      read_state

      expect(response.parsed_body).to eq('estado' => 'apagado', 'criado_em' => nil)
      expect(state_request('comment-1')).to have_been_made.twice
    end

    it 'does not read a removed comment from an isolated 100 on a comment that exists' do
      stub_request(:get, "#{graph}/comment-1").with(query: hash_including(fields: 'hidden,timestamp'))
                                              .to_return(json_response(400, meta_error(100, subcode: 33)))
                                              .then.to_return(json_response(200, { id: 'comment-1', timestamp: meta_time(1.hour.ago) }))

      read_state

      expect(response.parsed_body['estado']).to eq('visivel')
    end

    it 'reads unavailable, never removed, when the control read shows a missing permission' do
      stub_request(:get, "#{graph}/comment-1").with(query: hash_including(fields: 'hidden,timestamp'))
                                              .to_return(json_response(400, meta_error(100, subcode: 33)))
      stub_media_comments(readable: false)

      read_state

      expect(response.parsed_body).to eq('estado' => 'indisponivel', 'criado_em' => nil)
    end

    it 'reads unavailable on a 5xx' do
      stub_request(:get, "#{graph}/comment-1").with(query: hash_including(fields: 'hidden,timestamp')).to_return(status: 503, body: '')

      read_state

      expect(response.parsed_body).to eq('estado' => 'indisponivel', 'criado_em' => nil)
    end

    it 'does not read an id that is not a comment of the conversation' do
      seeded_comment('comment-outro', from_id: 'igsid-rui')

      read_state('comment-outro')

      expect(response).to have_http_status(:not_found)
      expect(state_request('comment-outro')).not_to have_been_made
    end

    it 'refuses an agent who is not a member of the inbox' do
      outsider = create(:user, account: account, role: :agent)

      get "/api/v1/accounts/#{account.id}/conversations/#{comment.conversation.display_id}/instagram_comments/comment-1",
          headers: outsider.create_new_auth_token, as: :json

      expect(response).to have_http_status(:unauthorized)
    end
  end

  describe 'a DM quoting a message of another conversation' do
    it 'keeps the quoted external id' do
      comment = seeded_comment
      stub_state('comment-1')
      stub_private_reply('mid-privada-1')
      deliver(reply(comment.conversation, attrs: { i3m_destino: 'privada', i3m_comentario: 'comment-1' }))
      dm = {
        id: channel.instagram_id, time: Time.current.to_i,
        messaging: [{ sender: { id: 'igsid-ana' }, recipient: { id: channel.instagram_id }, timestamp: Time.current.to_i,
                      message: { mid: 'mid-dm-2', text: 'Quanto custa?', reply_to: { mid: 'mid-privada-1' } } }]
      }.with_indifferent_access
      stub_request(:get, %r{#{graph}/igsid-ana}).to_return(json_response(200, { id: 'igsid-ana', username: 'ana_teste' }))

      Webhooks::InstagramEventsJob.perform_now([dm])

      dm_message = inbox.messages.find_by!(source_id: 'mid-dm-2')
      expect(dm_message.conversation).not_to eq(comment.conversation)
      expect(dm_message.content_attributes['in_reply_to_external_id']).to eq('mid-privada-1')
      expect(dm_message.content_attributes['in_reply_to']).to be_nil
    end
  end

  describe 'rake tasks' do
    let!(:other_channel) { create(:channel_instagram, account: account, instagram_id: 'ig-outra-conta') }
    let(:messaging_fields) { %w[messages message_reactions messaging_seen] }

    def subscription(target, fields)
      stub_request(:post, "#{graph}/#{target.instagram_id}/subscribed_apps")
        .with(query: { access_token: target.access_token, subscribed_fields: fields })
        .to_return(json_response(200, { success: true }))
    end

    before do
      channel
      WebMock::RequestRegistry.instance.reset!
      Rake::Task['instagram:resubscribe_comments'].reenable
      Rake::Task['instagram:unsubscribe_comments'].reenable
    end

    around { |example| with_instagram_comments_enabled { example.run } }

    it 'refuses to subscribe without an inbox' do
      expect { Rake::Task['instagram:resubscribe_comments'].invoke }.to raise_error(SystemExit).and output(/inbox/i).to_stderr
      expect(a_request(:post, /subscribed_apps/)).not_to have_been_made
    end

    it 'subscribes only the given inbox to comments' do
      mine = subscription(channel, messaging_fields + %w[comments])

      expect { Rake::Task['instagram:resubscribe_comments'].invoke(inbox.id.to_s) }.to output(/Subscribed to comments/).to_stdout

      expect(mine).to have_been_made.once
      expect(a_request(:post, "#{graph}/#{other_channel.instagram_id}/subscribed_apps")).not_to have_been_made
    end

    it 'refuses to unsubscribe without an inbox' do
      expect { Rake::Task['instagram:unsubscribe_comments'].invoke }.to raise_error(SystemExit).and output(/inbox/i).to_stderr
      expect(a_request(:post, /subscribed_apps/)).not_to have_been_made
    end

    it 'unsubscribes only the given inbox from comments and keeps its direct messages' do
      mine = subscription(channel, messaging_fields)

      expect { Rake::Task['instagram:unsubscribe_comments'].invoke(inbox.id.to_s) }.to output(/Unsubscribed from comments/).to_stdout

      expect(mine).to have_been_made.once
      expect(a_request(:delete, /subscribed_apps/)).not_to have_been_made
      expect(a_request(:post, "#{graph}/#{other_channel.instagram_id}/subscribed_apps")).not_to have_been_made
    end
  end
end
