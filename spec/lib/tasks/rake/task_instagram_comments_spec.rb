require 'rake'
require 'rails_helper'

RSpec.describe Rake::Task do
  describe 'instagram:resubscribe_comments' do
    subject(:task) { described_class['instagram:resubscribe_comments'] }

    let!(:channel) { create(:channel_instagram) }
    let(:messaging_fields) { %w[messages message_reactions messaging_seen] }

    def stub_subscription(fields, success:)
      stub_request(:post, "#{channel.base_uri}/#{channel.instagram_id}/subscribed_apps")
        .with(query: { access_token: channel.access_token, subscribed_fields: fields })
        .to_return(status: 200, body: { success: success }.to_json, headers: { 'Content-Type' => 'application/json' })
    end

    before do
      task.reenable
      WebMock::RequestRegistry.instance.reset!
    end

    it 'refuses to run while Instagram comments are disabled' do
      GlobalConfig.clear_cache

      expect { task.invoke(channel.inbox.id.to_s) }.to raise_error(SystemExit).and output(/ENABLE_INSTAGRAM_CHANNEL_COMMENTS/).to_stderr
    end

    context 'when Instagram comments are enabled' do
      around { |example| with_instagram_comments_enabled { example.run } }

      it 'reports channels subscribed to comments' do
        stub_subscription(messaging_fields + %w[comments], success: true)

        expect { task.invoke(channel.inbox.id.to_s) }.to output(/Subscribed to comments: channel ##{channel.id}/).to_stdout
        expect(channel.reload.reauthorization_required?).to be false
      end

      it 'reports channels that need reconnection without disabling their direct messages' do
        stub_subscription(messaging_fields + %w[comments], success: false)
        messaging = stub_subscription(messaging_fields, success: true)

        expect { task.invoke(channel.inbox.id.to_s) }.to output(/Need reconnection to receive comments: channel ##{channel.id}/).to_stdout
        expect(messaging).to have_been_requested.once
        expect(channel.reload.reauthorization_required?).to be false
      end

      it 'refuses a channel that already requires reauthorization' do
        channel.prompt_reauthorization!

        expect { task.invoke(channel.inbox.id.to_s) }.to raise_error(SystemExit).and output(/requires reauthorization/).to_stderr
        expect(a_request(:post, /subscribed_apps/)).not_to have_been_made
      end
    end
  end
end
