# == Schema Information
#
# Table name: crmware_instagram_private_replies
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
#  index_crmware_ig_private_replies_on_inbox_and_comment  (inbox_id,comment_id) UNIQUE
#

# CrmWare (i3m #73): one private reply per Instagram comment, whoever sends it (bot, agent, retry, a
# second job of the same message). The claim is committed before the POST.
#   em_curso - an attempt holds the comment (in flight, or its worker died: treated as sent)
#   adiada   - the POST provably did not leave; only the same message may claim it again
#   incerta  - the POST left and its outcome is unknown; never repeated
#   enviada  - Meta accepted the reply
#   recusada - Meta refused it; the comment is not released
# A row is deleted only when no POST was made for it (comment hidden, removed or out of the window).
class CrmwareInstagramPrivateReply < ApplicationRecord
  ESTADOS = %w[em_curso adiada incerta enviada recusada].freeze
  UNIQUE_INDEX = :index_crmware_ig_private_replies_on_inbox_and_comment

  validates :inbox_id, :comment_id, :message_id, presence: true
  validates :estado, inclusion: { in: ESTADOS }

  # :claimed - this attempt may POST; :busy - the same message already holds it; :taken - refused
  def self.claim!(message, comment_id)
    message.with_lock do
      next :claimed if insert_claim(message, comment_id)

      reclaim(message, find_by!(inbox_id: message.inbox_id, comment_id: comment_id))
    end
  end

  def self.insert_claim(message, comment_id)
    now = Time.current
    # insert_all is the atomic INSERT ... ON CONFLICT DO NOTHING on the unique index; the row is fixed here.
    insert_all( # rubocop:disable Rails/SkipsModelValidations
      [{ inbox_id: message.inbox_id, comment_id: comment_id, message_id: message.id, estado: 'em_curso', created_at: now, updated_at: now }],
      unique_by: UNIQUE_INDEX
    ).rows.any?
  end

  def self.reclaim(message, claim)
    return :taken if claim.message_id != message.id || claim.estado == 'recusada'
    return :busy unless claim.estado == 'adiada'

    claim.update!(estado: 'em_curso')
    :claimed
  end
  private_class_method :insert_claim, :reclaim

  def self.for_message(message, comment_id)
    find_by!(inbox_id: message.inbox_id, comment_id: comment_id, message_id: message.id)
  end
end
