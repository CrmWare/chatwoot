# CrmWare (i3m #73): one private reply per Instagram comment, and one attempt per public reply message.
# A row claims the attempt before the POST; it is removed only when no POST was made for it, or, for a
# public reply, when Meta refused it.
class CreateCrmwareInstagramPrivateReplies < ActiveRecord::Migration[7.1]
  def change
    create_table :crmware_instagram_private_replies do |t|
      t.bigint :inbox_id, null: false
      t.string :comment_id, null: false
      t.bigint :message_id, null: false
      t.string :estado, null: false
      t.timestamps
    end
    add_index :crmware_instagram_private_replies, [:inbox_id, :comment_id],
              unique: true, name: 'index_crmware_ig_private_replies_on_inbox_and_comment'

    create_table :crmware_instagram_public_replies do |t|
      t.bigint :inbox_id, null: false
      t.string :comment_id, null: false
      t.bigint :message_id, null: false
      t.string :estado, null: false
      t.timestamps
    end
    add_index :crmware_instagram_public_replies, :message_id, unique: true, name: 'index_crmware_ig_public_replies_on_message'
  end
end
