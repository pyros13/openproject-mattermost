# frozen_string_literal: true

class AddPostToGroupToMattermostProjectSettings < ActiveRecord::Migration[7.1]
  def up
    add_column :mattermost_project_settings, :post_to_group, :boolean, null: false, default: false

    # Projects already set to the channel, or both, keep posting there.
    execute <<~SQL.squish
      UPDATE mattermost_project_settings
      SET post_to_group = TRUE
      WHERE notify_mode IN ('group', 'both')
    SQL
  end

  def down
    remove_column :mattermost_project_settings, :post_to_group
  end
end
