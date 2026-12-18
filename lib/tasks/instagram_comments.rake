# CrmWare (i3m #73): subscribing to and cancelling `comments` take one inbox, never every channel.
# Output and logs carry ids and error classes only.
module InstagramCommentsTask
  module_function

  def channel_for!(inbox_id)
    abort 'Pass the inbox id: rake "instagram:<task>[INBOX_ID]".' if inbox_id.blank?

    channel = Inbox.find_by(id: inbox_id)&.channel
    abort "Inbox #{inbox_id.to_i} is not an Instagram inbox." unless channel.is_a?(Channel::Instagram)

    channel
  end

  def restore_messaging_subscription(channel)
    channel.unsubscribe_comments!
    true
  rescue StandardError => e
    Rails.logger.error("Instagram channel ##{channel.id} messaging subscription failed: #{e.class}")
    false
  end
end

namespace :instagram do
  desc 'Subscribe one Instagram inbox to the comments webhook field: rake "instagram:resubscribe_comments[INBOX_ID]"'
  task :resubscribe_comments, [:inbox_id] => :environment do |_task, args|
    abort 'Enable ENABLE_INSTAGRAM_CHANNEL_COMMENTS in Super Admin before running this task.' unless Channel::Instagram.comments_enabled?

    channel = InstagramCommentsTask.channel_for!(args[:inbox_id])
    abort "Instagram channel ##{channel.id} requires reauthorization." if channel.reauthorization_required?

    begin
      channel.subscribe_comments!
      puts "Subscribed to comments: channel ##{channel.id}."
    rescue StandardError => e
      # Tokens granted before comment management was requested cannot subscribe to
      # `comments`. Reconnecting the inbox grants the permission and resubscribes.
      Rails.logger.warn("Instagram channel ##{channel.id} cannot receive comments until it is reconnected: #{e.class}")
      puts "Need reconnection to receive comments: channel ##{channel.id}."
      restored = InstagramCommentsTask.restore_messaging_subscription(channel)
      puts "Messaging subscription could not be confirmed: channel ##{channel.id}." unless restored
    end
  end

  desc 'Cancel the comments webhook field of one Instagram inbox, keeping its direct messages: rake "instagram:unsubscribe_comments[INBOX_ID]"'
  task :unsubscribe_comments, [:inbox_id] => :environment do |_task, args|
    channel = InstagramCommentsTask.channel_for!(args[:inbox_id])

    begin
      channel.unsubscribe_comments!
      puts "Unsubscribed from comments: channel ##{channel.id}."
    rescue StandardError => e
      Rails.logger.error("Instagram channel ##{channel.id} comments unsubscription failed: #{e.class}")
      abort "Comments unsubscription failed: channel ##{channel.id}. Retry before disabling ENABLE_INSTAGRAM_CHANNEL_COMMENTS."
    end
  end
end
