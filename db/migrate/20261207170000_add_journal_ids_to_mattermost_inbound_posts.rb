# frozen_string_literal: true

class AddJournalIdsToMattermostInboundPosts < ActiveRecord::Migration[7.1]
  def change
    add_column :mattermost_inbound_posts, :journal_ids, :string
  end
end
