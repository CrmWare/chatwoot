# == Schema Information
#
# Table name: crmware_instagram_public_replies
#
#  id         :bigint           not null, primary key
#  estado     :string           not null
#  created_at :datetime         not null
#  updated_at :datetime         not null
#  comment_id :string           not null
#  inbox_id   :bigint           not null
#  message_id :bigint           not null
#
# Indexes
#
#  index_crmware_ig_public_replies_on_message  (message_id) UNIQUE
#

# CrmWare (i3m #73): one POST per public reply message, against Sidekiq retries, a requeue on restart
# or a second job. It does not limit how many public replies a comment gets. Same states as
# CrmwareInstagramPrivateReply; a refused attempt published nothing and is deleted, so it may be retried.
class CrmwareInstagramPublicReply < ApplicationRecord
  ESTADOS = CrmwareInstagramPrivateReply::ESTADOS
  UNIQUE_INDEX = :index_crmware_ig_public_replies_on_message

  validates :inbox_id, :comment_id, :message_id, presence: true
  validates :estado, inclusion: { in: ESTADOS }

  # :claimed - this attempt may POST; :busy - an attempt of this message is in flight or was made
  def self.claim!(message, comment_id)
    message.with_lock do
      now = Time.current
      # insert_all is the atomic INSERT ... ON CONFLICT DO NOTHING on the unique index; the row is fixed here.
      inserted = insert_all( # rubocop:disable Rails/SkipsModelValidations
        [{ inbox_id: message.inbox_id, comment_id: comment_id, message_id: message.id, estado: 'em_curso', created_at: now, updated_at: now }],
        unique_by: UNIQUE_INDEX
      ).rows.any?
      next :claimed if inserted

      claim = lock.find_by!(message_id: message.id)
      next :busy unless claim.estado == 'adiada'

      claim.update!(estado: 'em_curso')
      :claimed
    end
  end

  def self.for_message(message, _comment_id)
    find_by!(message_id: message.id)
  end
end
