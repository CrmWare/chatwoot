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

module RedactedJobExceptionLogging
  %i[enqueue enqueue_at perform enqueue_retry retry_stopped discard].each do |event_name|
    define_method(event_name) do |event|
      error = event.payload[:exception_object]
      return super(event) if error.nil?

      event.payload[:exception_object] = RedactedJobError.new(error)
      super(event)
    ensure
      event.payload[:exception_object] = error if error
    end
  end
end

ActiveSupport.on_load(:active_job) { ActiveJob::LogSubscriber.prepend(RedactedJobExceptionLogging) }
