# frozen_string_literal: true

module Mattermost
  class AdminSettingsController < ::ApplicationController
    layout "admin"

    menu_item :plugin_mattermost

    before_action :require_admin

    def show
      @settings = plugin_settings
      @plugin_version = OpenProject::Mattermost::VERSION
      @plugin_root = OpenProject::Mattermost::Engine.root.to_s
    end

    def update
      merged = plugin_settings.merge(settings_params)
      merged["bot_token"] = plugin_settings[:bot_token] if merged["bot_token"].blank?
      if params[:card_fields]
        merged["card_fields"] = OpenProject::Mattermost::CardFields.normalize(params[:card_fields])
      end
      Mattermost::BotConfig.write!(merged)
      flash[:notice] = I18n.t(:notice_successful_update)
      redirect_to mattermost_admin_settings_path
    end

    def test
      me = OpenProject::Mattermost::Dispatcher.new.test_bot
      name = me["username"] || me["nickname"] || me["id"]
      flash[:notice] = I18n.t(:notice_mattermost_bot_ok, name: name)
    rescue OpenProject::Mattermost::Client::Error => e
      flash[:error] = e.message
    rescue StandardError => e
      flash[:error] = "#{e.class}: #{e.message}"
    ensure
      redirect_to mattermost_admin_settings_path
    end

    def version
      loaded = OpenProject::Mattermost::VERSION
      disk, path = disk_version
      if disk.present? && disk != loaded
        flash[:error] = I18n.t(
          :error_mattermost_version_mismatch,
          loaded: loaded,
          disk: disk,
          path: path
        )
      else
        flash[:notice] = I18n.t(:notice_mattermost_version, version: loaded, path: path)
      end
    rescue StandardError => e
      flash[:error] = "#{e.class}: #{e.message}"
    ensure
      redirect_to mattermost_admin_settings_path
    end

    private

    def plugin_settings
      Mattermost::BotConfig.settings
    end

    def settings_params
      params.require(:settings).permit(:server_url, :bot_token, :bot_name).to_h.stringify_keys
    end

    def disk_version
      root = OpenProject::Mattermost::Engine.root
      file = File.join(root.to_s, "lib/open_project/mattermost/version.rb")
      text = File.read(file)
      found = text[/VERSION\s*=\s*"([^"]+)"/, 1]
      [found, file]
    rescue StandardError
      [nil, OpenProject::Mattermost::Engine.root.to_s]
    end
  end
end
