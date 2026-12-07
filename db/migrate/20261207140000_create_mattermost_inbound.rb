# frozen_string_literal: true

class CreateMattermostInbound < ActiveRecord::Migration[7.1]
  def change
    create_table :mattermost_inbound_posts do |t|
      t.string :mm_post_id, null: false
      t.string :channel_id
      t.string :root_id
      t.string :mm_user_id
      t.references :work_package, foreign_key: { on_delete: :cascade }, index: true
      t.bigint :journal_id
      t.bigint :op_user_id
      t.timestamps
    end
    add_index :mattermost_inbound_posts, :mm_post_id, unique: true
    add_index :mattermost_inbound_posts, :journal_id

    create_table :mattermost_channel_cursors do |t|
      t.string :channel_id, null: false
      t.bigint :synced_at_ms, null: false, default: 0
      t.timestamps
    end
    add_index :mattermost_channel_cursors, :channel_id, unique: true
  end
end
