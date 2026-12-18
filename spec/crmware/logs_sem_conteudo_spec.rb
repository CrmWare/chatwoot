require 'rails_helper'

# CrmWare (i3m #62): no message content and no contact identifier reaches the logs.
# Every marker below is fictitious. A log line may carry a class, internal ids and an error code.
RSpec.describe 'CrmWare logs without content or contact identifiers', :aggregate_failures, type: :request do
  let(:sender_marker) { 'ZQXREM-1' }
  let(:content_marker) { 'ZQXCON-2 quero um T2 em Odivelas' }
  let(:provider_marker) { 'ZQXFOR-3 recusado pelo fornecedor' }
  let(:meta_marker) { 'ZQXMETA-5 perfil recusado' }
  let(:sender_phone) { '351912000555' }
  let(:account) { create(:account) }
  let(:log_io) { StringIO.new }
  let(:app_secret) { 'crmware-test-secret' }

  around do |example|
    # A plain logger: a second tagged logger in the broadcast would run each tagged block twice.
    sink = ActiveSupport::Logger.new(log_io, level: Logger::INFO)
    observed = [Rails.logger, ActiveJob::Base.logger, ActionMailer::Base.logger, ActionController::Base.logger].uniq
    observed.each { |logger| logger.broadcast_to(sink) }
    example.run
  ensure
    observed&.each { |logger| logger.stop_broadcasting_to(sink) }
  end

  before do
    InstallationConfig.where(name: %w[WHATSAPP_APP_SECRET FB_APP_SECRET INSTAGRAM_APP_SECRET INSTAGRAM_UNIFIED_APP_SECRET]).delete_all
    GlobalConfig.clear_cache
  end

  def log
    log_io.string
  end

  # Lists the offending lines, so a failure shows exactly what leaked.
  def leaked_lines
    log.lines.grep(/zqx|912000555/i)
  end

  def expect_clean_log
    expect(log).not_to be_empty
    expect(leaked_lines).to eq([])
  end

  def signed_post(path, body)
    signature = "sha256=#{OpenSSL::HMAC.hexdigest('SHA256', app_secret, body)}"
    with_modified_env(WHATSAPP_APP_SECRET: app_secret, INSTAGRAM_APP_SECRET: app_secret) do
      post path, params: body, headers: { 'CONTENT_TYPE' => 'application/json', 'X-Hub-Signature-256' => signature }
    end
  end

  describe 'WhatsApp webhook' do
    let(:channel) { create(:channel_whatsapp, account: account, provider: 'whatsapp_cloud', sync_templates: false, validate_provider_config: false) }

    def whatsapp_body(message)
      {
        object: 'whatsapp_business_account',
        entry: [{
          id: 'waba-teste',
          changes: [{
            field: 'messages',
            value: {
              messaging_product: 'whatsapp',
              metadata: { display_phone_number: channel.phone_number.delete('+'), phone_number_id: channel.provider_config['phone_number_id'] },
              contacts: [{ profile: { name: sender_marker }, wa_id: sender_phone }],
              messages: [message]
            }
          }]
        }]
      }.to_json
    end

    it 'keeps the content in the message and out of the logs, on enqueue and on perform' do
      body = whatsapp_body({ from: sender_phone, id: 'wamid.teste-1', timestamp: Time.current.to_i.to_s, type: 'text',
                             text: { body: content_marker } })

      signed_post("/webhooks/whatsapp/#{channel.phone_number}", body)

      expect(response).to have_http_status(:ok)
      expect(Webhooks::WhatsappEventsJob).to have_been_enqueued
      expect(log).to include('Processing by Webhooks::WhatsappController#process_payload')
      expect(log).to include('Enqueued Webhooks::WhatsappEventsJob')
      expect_clean_log

      perform_enqueued_jobs(only: Webhooks::WhatsappEventsJob)

      expect(channel.inbox.messages.last.content).to eq(content_marker)
      expect(channel.inbox.contacts.last.name).to eq(sender_marker)
      expect(log).to include('Performing Webhooks::WhatsappEventsJob')
      expect_clean_log
    end

    it 'logs a WhatsApp error event without the sender' do
      body = whatsapp_body({ from: sender_phone, id: 'wamid.teste-2', timestamp: Time.current.to_i.to_s, type: 'unsupported',
                             errors: [{ code: 131_051, title: 'Message type unknown' }] })

      signed_post("/webhooks/whatsapp/#{channel.phone_number}", body)
      perform_enqueued_jobs(only: Webhooks::WhatsappEventsJob)

      expect(response).to have_http_status(:ok)
      expect(channel.inbox.messages.last.content_attributes['is_unsupported']).to be(true)
      expect(log).to match(/Whatsapp Error.*\b131051\b/)
      expect_clean_log
    end
  end

  describe 'Instagram webhook' do
    let(:ig_channel) { create(:channel_instagram, account: account, instagram_id: 'ig-business-teste') }
    let(:ig_inbox) { ig_channel.inbox }

    def instagram_body(sender_id, text, recipient_id = ig_channel.instagram_id)
      {
        object: 'instagram',
        entry: [{
          id: recipient_id,
          time: Time.current.to_i,
          messaging: [{
            sender: { id: sender_id },
            recipient: { id: recipient_id },
            timestamp: Time.current.to_i,
            message: { mid: "mid-#{SecureRandom.hex(4)}", text: text }
          }]
        }]
      }.to_json
    end

    it 'keeps the content in the message and out of the logs, on enqueue and on perform' do
      contact = create(:contact, account: account, name: 'Contacto existente')
      create(:contact_inbox, contact: contact, inbox: ig_inbox, source_id: sender_marker)

      signed_post('/webhooks/instagram', instagram_body(sender_marker, content_marker))

      expect(response).to have_http_status(:ok)
      expect(Webhooks::InstagramEventsJob).to have_been_enqueued
      expect(log).to include('Enqueued Webhooks::InstagramEventsJob')
      expect_clean_log

      perform_enqueued_jobs(only: Webhooks::InstagramEventsJob)

      expect(ig_inbox.messages.last.content).to eq(content_marker)
      expect(log).to include('Performing Webhooks::InstagramEventsJob')
      expect_clean_log
    end

    it 'logs a Meta test event without the event' do
      body = {
        object: 'instagram',
        entry: [{
          id: '0', time: Time.current.to_i,
          changes: [{ field: 'messages',
                      value: { sender: { id: sender_marker }, recipient: { id: 'ig-teste' }, timestamp: Time.current.to_i.to_s,
                               message: { mid: 'mid-teste', text: content_marker } } }]
        }]
      }.to_json

      signed_post('/webhooks/instagram', body)
      perform_enqueued_jobs(only: Webhooks::InstagramEventsJob)

      expect(response).to have_http_status(:ok)
      expect(log).to include('Processing Instagram test webhook event')
      expect_clean_log
    end

    it 'logs a refused profile fetch on the first DM with the error code only' do
      error = { error: { message: meta_marker, type: 'IGApiException', code: 613, error_subcode: 2_534_014 } }
      stub_request(:get, %r{graph\.instagram\.com/v22\.0/#{sender_marker}})
        .to_return(status: 400, body: error.to_json, headers: { 'Content-Type' => 'application/json' })

      signed_post('/webhooks/instagram', instagram_body(sender_marker, content_marker))
      perform_enqueued_jobs(only: Webhooks::InstagramEventsJob)

      expect(response).to have_http_status(:ok)
      expect(a_request(:get, %r{graph\.instagram\.com/v22\.0/#{sender_marker}})).to have_been_made
      expect(log).to match(/\[InstagramUserFetchError\].*\b613\b/).and include("inbox_id #{ig_inbox.id}")
      expect_clean_log
    end

    it 'logs a refused profile fetch through a Facebook page with the error code only' do
      page_channel = create(:channel_instagram_fb_page, account: account, instagram_id: 'ig-page-teste')
      page_inbox = create(:inbox, channel: page_channel, account: account, greeting_enabled: false)
      graph = instance_double(Koala::Facebook::API)
      allow(Koala::Facebook::API).to receive(:new).and_return(graph)
      allow(graph).to receive(:get_object).and_raise(
        Koala::Facebook::ClientError.new(400, '', { 'message' => "#{meta_marker} (#{sender_marker})", 'type' => 'OAuthException', 'code' => 613 })
      )

      signed_post('/webhooks/instagram', instagram_body(sender_marker, content_marker, page_channel.instagram_id))
      perform_enqueued_jobs(only: Webhooks::InstagramEventsJob)

      expect(response).to have_http_status(:ok)
      expect(graph).to have_received(:get_object)
      expect(log).to match(/\[FacebookUserFetchClientError\].*\b613\b/).and include("inbox_id #{page_inbox.id}")
      expect_clean_log
    end

    {
      230 => /\[Instagram User Consent Required\].*\b230\b/,
      9010 => /\[Instagram User Not Found\].*\b9010\b/
    }.each do |code, control|
      it "logs an ignored #{code} profile error through a Facebook page with the error code only" do
        page_channel = create(:channel_instagram_fb_page, account: account, instagram_id: 'ig-page-teste')
        create(:inbox, channel: page_channel, account: account, greeting_enabled: false)
        graph = instance_double(Koala::Facebook::API)
        allow(Koala::Facebook::API).to receive(:new).and_return(graph)
        allow(graph).to receive(:get_object).and_raise(
          Koala::Facebook::ClientError.new(400, '', { 'message' => "#{meta_marker} (#{sender_marker})", 'type' => 'OAuthException', 'code' => code })
        )

        signed_post('/webhooks/instagram', instagram_body(sender_marker, content_marker, page_channel.instagram_id))
        perform_enqueued_jobs(only: Webhooks::InstagramEventsJob)

        expect(response).to have_http_status(:ok)
        expect(log).to match(control)
        expect_clean_log
      end
    end
  end

  describe 'refused sends' do
    let(:agent) { create(:user, account: account, role: :agent) }

    def reply_as_agent(conversation)
      post "/api/v1/accounts/#{account.id}/conversations/#{conversation.display_id}/messages",
           params: { content: content_marker, private: false },
           headers: agent.create_new_auth_token,
           as: :json
    end

    def conversation_with_incoming(inbox, source_id)
      contact = create(:contact, account: account, name: 'Contacto existente', phone_number: "+#{sender_phone}")
      contact_inbox = create(:contact_inbox, contact: contact, inbox: inbox, source_id: source_id)
      conversation = create(:conversation, account: account, inbox: inbox, contact: contact, contact_inbox: contact_inbox)
      create(:message, account: account, inbox: inbox, conversation: conversation, message_type: :incoming, sender: contact)
      create(:inbox_member, user: agent, inbox: inbox)
      conversation
    end

    it 'logs an Instagram refusal without the response body or the outgoing params' do
      channel = create(:channel_instagram, account: account, instagram_id: 'ig-business-envio')
      conversation = conversation_with_incoming(channel.inbox, sender_marker)
      error = { error: { message: provider_marker, type: 'OAuthException', code: 613 } }
      stub_request(:post, %r{graph\.instagram\.com/v22\.0/.*/messages})
        .to_return(status: 400, body: error.to_json, headers: { 'Content-Type' => 'application/json' })

      reply_as_agent(conversation)
      perform_enqueued_jobs(only: SendReplyJob)

      expect(response).to have_http_status(:ok)
      expect(conversation.messages.outgoing.last.status).to eq('failed')
      expect(log).to include('Performing SendReplyJob').and match(/Instagram response.*\b613\b/)
      expect_clean_log
    end

    it 'logs a WhatsApp refusal without the response body' do
      channel = create(:channel_whatsapp, account: account, provider: 'whatsapp_cloud', sync_templates: false, validate_provider_config: false)
      conversation = conversation_with_incoming(channel.inbox, sender_phone)
      error = { error: { message: provider_marker, type: 'OAuthException', code: 131_000 } }
      stub_request(:post, %r{graph\.facebook\.com/.*/messages})
        .to_return(status: 400, body: error.to_json, headers: { 'Content-Type' => 'application/json' })

      reply_as_agent(conversation)
      perform_enqueued_jobs(only: SendReplyJob)

      expect(response).to have_http_status(:ok)
      expect(conversation.messages.outgoing.last.status).to eq('failed')
      expect(log).to include('Performing SendReplyJob').and match(/\b131000\b/)
      expect_clean_log
    end
  end

  describe 'website widget' do
    let(:web_widget) { create(:channel_widget, account: account) }
    let(:contact) { create(:contact, account: account, name: nil, email: nil, phone_number: nil) }
    let(:contact_inbox) { create(:contact_inbox, contact: contact, inbox: web_widget.inbox) }
    let(:token) { Widget::TokenService.new(payload: { source_id: contact_inbox.source_id, inbox_id: web_widget.inbox.id }).generate_token }

    def prechat
      patch '/api/v1/widget/contact',
            params: { website_token: web_widget.website_token, name: sender_marker, email: 'zqxrem-1@exemplo.test',
                      phone_number: "+#{sender_phone}", custom_attributes: { nif: 'ZQXNIF-4' } },
            headers: { 'X-Auth-Token' => token },
            as: :json
    end

    it 'updates the contact from the pre-chat form without logging it' do
      prechat

      expect(response).to have_http_status(:success)
      expect(contact.reload).to have_attributes(name: sender_marker, email: 'zqxrem-1@exemplo.test', phone_number: "+#{sender_phone}")
      expect(contact.custom_attributes).to eq('nif' => 'ZQXNIF-4')
      expect(log).to include('Processing by Api::V1::Widget::ContactsController#update')
      expect_clean_log
    end

    it 'discards a job whose record is gone without logging its arguments' do
      prechat
      expect(Avatar::AvatarFromGravatarJob).to have_been_enqueued
      contact.destroy!

      perform_enqueued_jobs(only: Avatar::AvatarFromGravatarJob)

      expect(log).to include('Avatar::AvatarFromGravatarJob').and include('ActiveJob::DeserializationError')
      expect_clean_log
    end

    it 'retries an Agent Bot webhook without logging the payload' do
      agent_bot = create(:agent_bot, account: account, outgoing_url: 'https://bot.exemplo.test/hook')
      create(:agent_bot_inbox, agent_bot: agent_bot, inbox: web_widget.inbox)
      allow(SafeFetch).to receive(:fetch).and_raise(SafeFetch::HttpError.new('500 Internal Server Error'))

      post api_v1_widget_messages_url,
           params: { website_token: web_widget.website_token, message: { content: content_marker } },
           headers: { 'X-Auth-Token' => token },
           as: :json
      perform_enqueued_jobs(only: AgentBots::WebhookJob)

      expect(response).to have_http_status(:success)
      expect(web_widget.inbox.messages.incoming.last.content).to eq(content_marker)
      expect(SafeFetch).to have_received(:fetch).at_least(:twice)
      expect(log).to include('[AgentBots::WebhookJob] attempt 1 failed Webhooks::Trigger::RetryableError')
      expect_clean_log
    end
  end

  describe 'MutexApplicationJob lock collision' do
    let(:channel) { create(:channel_whatsapp, account: account, provider: 'whatsapp_cloud', sync_templates: false, validate_provider_config: false) }
    let(:lock_key) { format(Redis::Alfred::WHATSAPP_MESSAGE_MUTEX, inbox_id: channel.inbox.id, sender_id: sender_phone) }
    let(:params) do
      {
        object: 'whatsapp_business_account', phone_number: channel.phone_number,
        entry: [{ changes: [{ value: {
          metadata: { phone_number_id: channel.provider_config['phone_number_id'], display_phone_number: channel.phone_number.delete('+') },
          contacts: [{ profile: { name: 'Pessoa' }, wa_id: sender_phone }],
          messages: [{ from: sender_phone, id: 'wamid.teste-3', timestamp: Time.current.to_i.to_s, type: 'text', text: { body: 'ola' } }]
        } }] }]
      }
    end

    after { Redis::LockManager.new.unlock(lock_key) }

    it 'keeps the lock key out of the log and of the exception' do
      Redis::LockManager.new.lock(lock_key, 30.seconds)

      Webhooks::WhatsappEventsJob.perform_now(params)

      expect(Webhooks::WhatsappEventsJob).to have_been_enqueued
      expect(log).to include('Webhooks::WhatsappEventsJob').and include('MutexApplicationJob::LockAcquisitionError')
      expect_clean_log
      expect { Webhooks::WhatsappEventsJob.new.with_lock(lock_key) { nil } }
        .to raise_error(MutexApplicationJob::LockAcquisitionError) { |error| expect(error.message).not_to include(sender_phone) }
    end
  end

  describe 'WhatsApp identity rotation' do
    it 'reports identifier collisions without the identifiers' do
      channel = create(:channel_whatsapp, account: account, provider: 'whatsapp_cloud', sync_templates: false, validate_provider_config: false)
      contact = create(:contact, account: account, phone_number: '+351912000444')
      create(:contact_inbox, inbox: channel.inbox, contact: contact, source_id: 'PT.ZQXREMANTERIOR')
      create(:contact_inbox, inbox: channel.inbox, contact: create(:contact, account: account), source_id: 'PT.ZQXREMATUAL')
      create(:contact_inbox, inbox: channel.inbox, contact: create(:contact, account: account), source_id: sender_phone)
      system = { type: 'user_changed_number', previous_user_id: 'PT.ZQXREMANTERIOR', user_id: 'PT.ZQXREMATUAL', wa_id: sender_phone }
      messages = [{ id: 'wamid-sistema', type: 'system', system: system }.with_indifferent_access]

      Whatsapp::UserIdRotationService.new(inbox: channel.inbox, messages: messages).perform

      expect(log.scan('identity rotation').size).to be >= 2
      expect_clean_log
    end

    it 'reports a phone already owned by another contact without the phone' do
      channel = create(:channel_whatsapp, account: account, provider: 'whatsapp_cloud', sync_templates: false, validate_provider_config: false)
      contact = create(:contact, account: account, phone_number: '+351912000444')
      create(:contact_inbox, inbox: channel.inbox, contact: contact, source_id: 'PT.ZQXREMANTERIOR')
      owner = create(:contact, account: account, phone_number: "+#{sender_phone}")
      system = { type: 'user_changed_number', previous_user_id: 'PT.ZQXREMANTERIOR', user_id: 'PT.ZQXREMATUAL', wa_id: sender_phone }
      messages = [{ id: 'wamid-sistema', type: 'system', system: system }.with_indifferent_access]

      Whatsapp::UserIdRotationService.new(inbox: channel.inbox, messages: messages).perform

      expect(contact.reload.phone_number).to be_nil
      expect(log).to match(/identity rotation: .*already belongs to contact #{owner.id} in account/)
      expect_clean_log
    end

    it 'keeps the identifier out of the rotation lock exception' do
      channel = create(:channel_whatsapp, account: account, provider: 'whatsapp_cloud', sync_templates: false, validate_provider_config: false)
      create(:contact_inbox, inbox: channel.inbox, contact: create(:contact, account: account), source_id: 'PT.ZQXREMANTERIOR')
      system = { type: 'user_changed_user_id', previous_user_id: 'PT.ZQXREMANTERIOR', user_id: 'PT.ZQXREMATUAL' }
      messages = [{ id: 'wamid-sistema', type: 'system', system: system }.with_indifferent_access]
      lock_key = format(Redis::Alfred::WHATSAPP_MESSAGE_MUTEX, inbox_id: channel.inbox.id, sender_id: 'PT.ZQXREMATUAL')
      stub_const('Whatsapp::UserIdRotationService::LOCK_RETRY_INTERVAL', 0)
      Redis::LockManager.new.lock(lock_key, 30.seconds)

      expect { Whatsapp::UserIdRotationService.new(inbox: channel.inbox, messages: messages).perform }
        .to raise_error(MutexApplicationJob::LockAcquisitionError) { |error| expect(error.message).not_to match(/zqx/i) }
    ensure
      Redis::LockManager.new.unlock(lock_key) if lock_key
    end
  end

  describe 'ContactInboxBuilder source id race' do
    it 'logs the retry without the source id' do
      channel = create(:channel_email, account: account)
      previous = create(:contact, account: account)
      create(:contact_inbox, contact: previous, inbox: channel.inbox, source_id: 'zqxrem-1@exemplo.test')
      contact = create(:contact, account: account)

      contact_inbox = ContactInboxBuilder.new(contact: contact, inbox: channel.inbox, source_id: 'zqxrem-1@exemplo.test').perform

      expect(contact_inbox.contact).to eq(contact)
      expect(log).to include('[ContactInboxBuilder] RecordNotUnique')
      expect_clean_log
    end
  end

  describe 'conversation transcript by email' do
    let(:agent) { create(:user, account: account, role: :agent) }
    let(:conversation) { create(:conversation, account: account) }

    around do |example|
      delivery_method = ActionMailer::Base.delivery_method
      ActionMailer::Base.delivery_method = :test
      example.run
    ensure
      ActionMailer::Base.delivery_method = delivery_method
    end

    it 'sends the transcript without logging the address' do
      create(:message, account: account, inbox: conversation.inbox, conversation: conversation, content: content_marker)
      create(:inbox_member, user: agent, inbox: conversation.inbox)

      with_modified_env(SMTP_ADDRESS: 'smtp.exemplo.test') do
        post "/api/v1/accounts/#{account.id}/conversations/#{conversation.display_id}/transcript",
             headers: agent.create_new_auth_token,
             params: { email: 'zqxrem-1@exemplo.test' },
             as: :json
        perform_enqueued_jobs(only: ActionMailer::MailDeliveryJob)
      end

      expect(response).to have_http_status(:ok)
      expect(ActionMailer::Base.deliveries.last.to).to eq(['zqxrem-1@exemplo.test'])
      expect(log).to include('Performing ActionMailer::MailDeliveryJob').and include('Delivered mail')
      expect_clean_log
    end
  end

  describe 'a job that raises under Sidekiq' do
    let(:channel) { create(:channel_whatsapp, account: account, provider: 'whatsapp_cloud', sync_templates: false, validate_provider_config: false) }
    let(:params) do
      {
        object: 'whatsapp_business_account', phone_number: channel.phone_number,
        entry: [{ changes: [{ value: {
          metadata: { phone_number_id: channel.provider_config['phone_number_id'], display_phone_number: channel.phone_number.delete('+') },
          contacts: [{ profile: { name: sender_marker }, wa_id: sender_phone }],
          messages: [{ from: sender_phone, id: 'wamid.teste-4', timestamp: Time.current.to_i.to_s, type: 'text', text: { body: content_marker } }]
        } }] }]
      }
    end

    around do |example|
      sidekiq_logger = Sidekiq.default_configuration.logger
      Sidekiq.default_configuration.logger = ActiveSupport::Logger.new(log_io, level: Logger::INFO)
      example.run
    ensure
      Sidekiq.default_configuration.logger = sidekiq_logger
    end

    # A real PG::UniqueViolation: its DETAIL line carries the source id, here the phone.
    def unique_violation
      existing = create(:contact_inbox, inbox: channel.inbox, contact: create(:contact, account: account), source_id: sender_phone)
      ContactInbox.transaction(requires_new: true) do
        ContactInbox.new(contact: existing.contact, inbox: channel.inbox, source_id: sender_phone).save!(validate: false)
      end
    rescue ActiveRecord::RecordNotUnique => e
      e
    end

    it 'logs the failure with the job class, ids and exception class only' do
      error = unique_violation
      expect(error.message).to include(sender_phone)
      allow(Whatsapp::IncomingMessageWhatsappCloudService).to receive(:new).and_raise(error)
      job_data = Webhooks::WhatsappEventsJob.new(params).serialize
      job_hash = { 'class' => 'Sidekiq::ActiveJob::Wrapper', 'wrapped' => 'Webhooks::WhatsappEventsJob', 'queue' => 'low',
                   'args' => [job_data], 'jid' => 'jid-teste', 'retry' => true }

      # What Sidekiq::Processor does: run the wrapper, then hand the exception to the error handlers.
      expect { Sidekiq::ActiveJob::Wrapper.new.perform(job_data) }.to raise_error(ActiveRecord::RecordNotUnique)
      Sidekiq.default_configuration.handle_exception(error, { context: 'Job raised exception', job: job_hash })

      expect(log).to include('Error performing Webhooks::WhatsappEventsJob').and include('ActiveRecord::RecordNotUnique')
      expect(log).to match(/Job raised exception.*Webhooks::WhatsappEventsJob.*jid-teste.*#{job_data['job_id']}.*ActiveRecord::RecordNotUnique/)
      expect_clean_log
    end

    context 'with Active Job retries and discards' do
      let(:failing_job) do
        Class.new(ApplicationJob) do
          cattr_accessor :error
          retry_on ActiveRecord::RecordNotUnique, wait: 0, attempts: 2

          def perform(_payload)
            raise self.class.error
          end
        end
      end
      let(:discarded_job) do
        Class.new(ApplicationJob) do
          cattr_accessor :error
          discard_on ActiveRecord::RecordNotUnique

          def perform(_payload)
            raise self.class.error
          end
        end
      end

      before do
        stub_const('CrmwareRetryProbeJob', failing_job)
        stub_const('CrmwareDiscardProbeJob', discarded_job)
      end

      it 'logs a retry and its exhaustion without the exception message' do
        CrmwareRetryProbeJob.error = unique_violation
        expect(CrmwareRetryProbeJob.error.message).to include(sender_phone)

        expect { perform_enqueued_jobs(only: CrmwareRetryProbeJob) { CrmwareRetryProbeJob.perform_later(content_marker) } }
          .to raise_error(Exception) # the test adapter wraps the exhausted RecordNotUnique

        expect(log).to match(/Retrying CrmwareRetryProbeJob .*ActiveRecord::RecordNotUnique/)
        expect(log).to match(/Stopped retrying CrmwareRetryProbeJob .*ActiveRecord::RecordNotUnique/)
        expect_clean_log
      end

      it 'logs a discard without the exception message' do
        CrmwareDiscardProbeJob.error = unique_violation
        CrmwareDiscardProbeJob.perform_later(content_marker)

        perform_enqueued_jobs(only: CrmwareDiscardProbeJob)

        expect(log).to match(/Discarded CrmwareDiscardProbeJob .*ActiveRecord::RecordNotUnique/)
        expect_clean_log
      end
    end

    it 'sends Sentry no job arguments' do
      require 'sentry-ruby'
      event = Sentry::ErrorEvent.new(configuration: Sentry::Configuration.new)
      event.contexts = { sidekiq: { 'context' => 'Job raised exception', 'class' => 'Sidekiq::ActiveJob::Wrapper',
                                    'wrapped' => 'Webhooks::WhatsappEventsJob', 'queue' => 'low', 'jid' => 'jid-teste',
                                    'args' => [Webhooks::WhatsappEventsJob.new(params).serialize] } }
      event.extra = { active_job: 'Webhooks::WhatsappEventsJob', arguments: [params], job_id: 'job-teste' }

      scrubbed = SentryJobScrubber.call(event, {})

      expect(scrubbed.contexts[:sidekiq]).to include('wrapped' => 'Webhooks::WhatsappEventsJob', 'jid' => 'jid-teste')
      expect(scrubbed.extra).to include(active_job: 'Webhooks::WhatsappEventsJob', job_id: 'job-teste')
      expect(scrubbed.to_hash.to_json).not_to match(/zqx|912000555/i)
    end
  end

  describe 'Captain audio transcription' do
    it 'makes no HTTP request when transcription is off for the account' do
      account.enable_features!('captain_integration')
      account.update!(audio_transcriptions: false)
      InstallationConfig.find_or_create_by!(name: 'CAPTAIN_OPEN_AI_API_KEY') { |config| config.value = 'test-api-key' }
      conversation = create(:conversation, account: account)
      message = create(:message, account: account, inbox: conversation.inbox, conversation: conversation, content: nil)
      any_request = stub_request(:any, /.*/)

      message.attachments.create!(account_id: account.id, file_type: :audio, file: fixture_file_upload('public/audio/widget/ding.mp3'))
      expect(Messages::AudioTranscriptionJob).to have_been_enqueued
      perform_enqueued_jobs(only: Messages::AudioTranscriptionJob)

      expect(any_request).not_to have_been_requested
      expect(log).to include('Performing Messages::AudioTranscriptionJob')
      expect_clean_log
    end
  end

  # CrmWare (i3m #73): Instagram comments, the post caption, the private reply, a handover code in an
  # outgoing text and the Meta error stay out of the logs.
  describe 'Instagram comments' do
    let(:markers) do
      { comment: 'ZQXCOM-1 qual o preço?', caption: 'ZQXLEG-2 Ref. IM1-26', private: 'ZQXPRI-3 resposta privada', code: 'Código: ZQXCOD-4' }
    end
    let(:ig_channel) { create(:channel_instagram, account: account, instagram_id: 'ig-business-comentarios') }
    let(:ig_inbox) { ig_channel.inbox }
    let(:agent) { create(:user, account: account, role: :agent) }
    let(:meta_refusal) { { error: { message: meta_marker, type: 'IGApiException', code: 551 } }.to_json }

    around { |example| with_instagram_comments_enabled { example.run } }

    def graph = 'https://graph.instagram.com/v22.0'
    def json_headers = { 'Content-Type' => 'application/json' }

    def stub_comment_state(comment_id)
      stub_request(:get, "#{graph}/#{comment_id}").with(query: hash_including(fields: 'hidden,timestamp'))
                                                  .to_return(status: 200, headers: json_headers,
                                                             body: { id: comment_id, hidden: false, timestamp: 1.hour.ago.utc.iso8601 }.to_json)
    end

    def comment_body(comment_id)
      {
        object: 'instagram',
        entry: [{
          id: ig_channel.instagram_id, time: Time.current.to_i,
          changes: [{ field: 'comments',
                      value: { from: { id: sender_marker, username: sender_marker }, media: { id: 'media-teste', media_product_type: 'FEED' },
                               id: comment_id, text: markers[:comment] } }]
        }]
      }.to_json
    end

    def receive_comment
      stub_comment_state('comment-teste')
      stub_request(:get, "#{graph}/media-teste").with(query: hash_including(fields: 'caption,permalink'))
                                                .to_return(status: 200, headers: json_headers,
                                                           body: { id: 'media-teste', caption: markers[:caption],
                                                                   permalink: 'https://www.instagram.com/p/zqx/' }.to_json)
      signed_post('/webhooks/instagram', comment_body('comment-teste'))
      perform_enqueued_jobs(only: Webhooks::InstagramEventsJob)
      create(:inbox_member, user: agent, inbox: ig_inbox)
      ig_inbox.messages.find_by!(source_id: 'comment-teste')
    end

    def reply_to(comment, content, destino)
      post "/api/v1/accounts/#{account.id}/conversations/#{comment.conversation.display_id}/messages",
           params: { content: content, private: false, content_attributes: { i3m_destino: destino, i3m_comentario: comment.source_id } },
           headers: agent.create_new_auth_token, as: :json
      perform_enqueued_jobs(only: SendReplyJob)
      comment.conversation.messages.outgoing.reorder(:id).last
    end

    it 'keeps the comment and the caption in the message and out of the logs' do
      comment = receive_comment

      expect(response).to have_http_status(:ok)
      expect(comment.content).to eq(markers[:comment])
      expect(comment.content_attributes['instagram_media_caption']).to eq(markers[:caption])
      expect(log).to include('Performing Webhooks::InstagramEventsJob').and include('Instagram Events Job Comment')
      expect_clean_log
    end

    it 'sends a private reply without logging it' do
      comment = receive_comment
      stub_request(:post, %r{graph\.instagram\.com/v22\.0/ig-business-comentarios/messages})
        .to_return(status: 200, headers: json_headers, body: { recipient_id: sender_marker, message_id: 'mid-zqx-privada' }.to_json)

      message = reply_to(comment, markers[:private], 'privada')

      expect(message).to have_attributes(content: markers[:private], source_id: 'mid-zqx-privada')
      expect(log).to include('Performing SendReplyJob')
      expect_clean_log
    end

    it 'logs a refused public reply carrying a code with the error code only' do
      comment = receive_comment
      stub_request(:post, %r{graph\.instagram\.com/v22\.0/comment-teste/replies})
        .to_return(status: 400, headers: json_headers, body: meta_refusal)

      message = reply_to(comment, markers[:code], 'publica')

      expect(message.external_error).to eq('i3m:recusa:551')
      expect(log).to match(/Instagram comment reply refused.*\b551\b/)
      expect_clean_log
    end

    it 'logs a refused private reply with the error code only' do
      comment = receive_comment
      stub_request(:post, %r{graph\.instagram\.com/v22\.0/ig-business-comentarios/messages})
        .to_return(status: 400, headers: json_headers, body: meta_refusal)

      message = reply_to(comment, markers[:private], 'privada')

      expect(message.external_error).to eq('i3m:recusa:551')
      expect(log).to match(/Instagram comment reply refused.*\b551\b/)
      expect_clean_log
    end

    it 'logs an unavailable comment state without the Meta error' do
      comment = receive_comment
      stub_request(:get, "#{graph}/comment-teste").with(query: hash_including(fields: 'hidden,timestamp'))
                                                  .to_return(status: 500, headers: json_headers,
                                                             body: { error: { message: meta_marker, code: 2 } }.to_json)

      get "/api/v1/accounts/#{account.id}/conversations/#{comment.conversation.display_id}/instagram_comments/comment-teste",
          headers: agent.create_new_auth_token, as: :json

      expect(response.parsed_body['estado']).to eq('indisponivel')
      expect(log).to match(/Instagram comment state unavailable.*\b2\b/)
      expect_clean_log
    end

    it 'logs a refused comments subscription without the Meta error' do
      unified = create(:channel_instagram, account: account, instagram_id: 'ig-unificado', auth_type: :unified_login)
      stub_request(:post, %r{graph\.facebook\.com/v22\.0/ig-unificado/subscribed_apps})
        .with(query: hash_including(subscribed_fields: 'messages,message_reactions,messaging_seen,comments'))
        .to_return(status: 400, headers: json_headers, body: { error: { message: meta_marker, code: 200 } }.to_json)
      stub_request(:post, %r{graph\.facebook\.com/v22\.0/ig-unificado/subscribed_apps})
        .with(query: hash_including(subscribed_fields: 'messages,message_reactions,messaging_seen'))
        .to_return(status: 200, headers: json_headers, body: { success: true }.to_json)

      unified.subscribe!

      expect(log).to match(/Instagram comments subscription unavailable for channel #{unified.id}/)
      expect_clean_log
    end

    it 'runs the subscription task without the Meta error in the log or the output' do
      stub_request(:post, %r{graph\.instagram\.com/v22\.0/ig-business-comentarios/subscribed_apps})
        .to_return(status: 400, headers: json_headers, body: { error: { message: meta_marker, code: 200 } }.to_json)
      Rake::Task['instagram:resubscribe_comments'].reenable

      expect { Rake::Task['instagram:resubscribe_comments'].invoke(ig_inbox.id.to_s) }
        .to output(satisfy { |out| out.include?('Need reconnection') && out !~ /zqx/i }).to_stdout
      expect(log).to match(/Instagram channel ##{ig_channel.id} cannot receive comments/)
      expect_clean_log
    end
  end
end
