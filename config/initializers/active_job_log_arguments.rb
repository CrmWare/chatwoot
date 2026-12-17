# CrmWare (i3m #62): job arguments carry message content and contact identifiers, so they never reach the logs.
# Set on ActiveJob::Base, so it also covers ActionMailer::MailDeliveryJob, which does not inherit from ApplicationJob.
ActiveSupport.on_load(:active_job) { self.log_arguments = false }
