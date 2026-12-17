# CrmWare (i3m #62): job arguments carry message content and contact identifiers, so Sentry gets the job
# class and ids only: the Sidekiq context (sentry-sidekiq) and the Active Job extra (sentry-rails).
module SentryJobScrubber
  SIDEKIQ_KEYS = %w[context class wrapped queue jid retry_count created_at enqueued_at failed_at].freeze

  def self.call(event, _hint)
    sidekiq = event.contexts[:sidekiq] || event.contexts['sidekiq']
    event.contexts[:sidekiq] = sidekiq.select { |key, _| SIDEKIQ_KEYS.include?(key.to_s) } if sidekiq
    event.contexts.delete('sidekiq')
    event.extra.delete(:arguments)
    event.extra.delete('arguments')
    event
  end
end

if ENV['SENTRY_DSN'].present?
  Sentry.init do |config|
    config.dsn = ENV['SENTRY_DSN']
    config.enabled_environments = %w[staging production]

    # To activate performance monitoring, set one of these options.
    # We recommend adjusting the value in production:
    config.traces_sample_rate = 0.1 if ENV['ENABLE_SENTRY_TRANSACTIONS']

    config.excluded_exceptions += ['Rack::Timeout::RequestTimeoutException', 'MutexApplicationJob::LockAcquisitionError']

    # to track post data in sentry
    config.send_default_pii = true unless ENV['DISABLE_SENTRY_PII']
    config.before_send = SentryJobScrubber.method(:call)
    config.before_send_transaction = SentryJobScrubber.method(:call)
  end
end
