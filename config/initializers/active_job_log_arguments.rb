# CrmWare (i3m #62): job arguments carry message content and contact identifiers, so they never reach the logs.
# Set on ActiveJob::Base, so it also covers ActionMailer::MailDeliveryJob, which does not inherit from ApplicationJob.
ActiveSupport.on_load(:active_job) { self.log_arguments = false }

# Exception messages can carry values too (a PG::UniqueViolation DETAIL holds the phone), so the Active Job
# error, retry and discard lines keep the exception class and backtrace, without the message.
class RedactedJobError < StandardError
  def initialize(error)
    super(error.class.name)
    set_backtrace(error.backtrace)
  end
end

# enqueue, enqueue_at and perform read payload[:exception_object]; enqueue_retry, retry_stopped and discard read payload[:error].
module RedactedJobExceptionLogging
  ERROR_KEYS = %i[exception_object error].freeze

  %i[enqueue enqueue_at perform enqueue_retry retry_stopped discard].each do |event_name|
    define_method(event_name) do |event|
      originals = event.payload.slice(*ERROR_KEYS).compact
      originals.each { |key, error| event.payload[key] = RedactedJobError.new(error) }
      super(event)
    ensure
      originals&.each { |key, error| event.payload[key] = error }
    end
  end
end

ActiveSupport.on_load(:active_job) { ActiveJob::LogSubscriber.prepend(RedactedJobExceptionLogging) }
