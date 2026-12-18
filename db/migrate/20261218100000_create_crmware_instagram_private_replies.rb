# CrmWare (i3m #73): one private reply per Instagram comment. A row claims the comment for one
# message before the POST; it is removed only when the POST provably never left.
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
  end
end
