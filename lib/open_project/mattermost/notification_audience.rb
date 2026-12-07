# frozen_string_literal: true

module OpenProject
  module Mattermost
    # Decides who gets a Mattermost DM the same way OpenProject decides who
    # gets an in-app notification. Project settings override the global row.
    # The task creator is treated as a watcher, because OpenProject puts the
    # owner on the watcher list by default. Their own comment text is still
    # not copied back; the card and field changes are.
    class NotificationAudience
      DEFAULT = {
        "assignee" => true,
        "responsible" => true,
        "mentioned" => true,
        "watched" => true,
        "shared" => true,
        "work_package_commented" => false,
        "work_package_created" => false,
        "work_package_processed" => false,
        "work_package_prioritized" => false,
        "work_package_scheduled" => false
      }.freeze

      def self.filter(members, work_package, journal, settings_for: nil)
        return members if journal.nil?

        settings = settings_for || preload(members, work_package.try(:project))
        members.select do |member|
          user = member.user
          setting = settings.respond_to?(:call) ? settings.call(user, work_package) : settings[user.try(:id)]
          allow?(user, work_package, journal, setting)
        end
      end

      def self.allow?(user, work_package, journal, setting)
        return false if user.nil?

        chosen = setting.nil? ? DEFAULT : setting
        reasons(user, work_package, journal).any? { |flag| on?(chosen, flag) }
      end

      def self.actor?(user, journal)
        id = journal.try(:user_id) || journal.try(:user).try(:id)
        id.present? && id.to_i == user.try(:id).to_i
      end

      def self.reasons(user, work_package, journal)
        flags = []
        flags << "assignee" if assignee?(user, work_package)
        flags << "responsible" if responsible?(user, work_package)
        flags << "watched" if watcher?(user, work_package)
        flags << "shared" if shared?(user, work_package)
        flags << "mentioned" if mentioned?(user, journal)
        if notes?(journal)
          flags << "work_package_commented"
        end
        if initial?(journal)
          flags << "work_package_created"
        else
          keys = detail_keys(journal)
          flags << "work_package_processed" if keys.include?("status_id") || keys.include?("status")
          flags << "work_package_prioritized" if keys.include?("priority_id") || keys.include?("priority")
          if keys.include?("start_date") || keys.include?("due_date") || keys.include?("date")
            flags << "work_package_scheduled"
          end
        end
        flags
      end

      def self.on?(setting, key)
        value = if setting.is_a?(Hash)
                  setting[key] || setting[key.to_s] || setting[key.to_sym]
                else
                  setting.try(key) || setting.try(:[], key) || setting.try(:[], key.to_s)
                end
        value == true || value == 1 || %w[t true 1].include?(value.to_s)
      end

      def self.preload(members, project)
        ids = members.filter_map { |member| member.user.try(:id) }
        return {} if ids.empty?
        return {} unless defined?(::NotificationSetting)

        rows = ::NotificationSetting.where(user_id: ids).to_a
        ids.each_with_object({}) do |id, map|
          mine = rows.select { |row| row.user_id == id }
          map[id] = mine.find { |row| project && row.project_id == project.id } ||
                    mine.find { |row| row.project_id.nil? }
        end
      rescue StandardError => e
        Dispatcher.log_error("notification settings", e)
        {}
      end

      def self.assignee?(user, work_package)
        holds?(work_package.try(:assigned_to), user)
      end

      def self.responsible?(user, work_package)
        holds?(work_package.try(:responsible), user)
      end

      def self.holds?(principal, user)
        return false if principal.nil? || user.nil?
        return true if principal.try(:id).to_i == user.try(:id).to_i
        return false unless Recipients.group?(principal)

        Recipients.group_users(principal).any? { |member| member.try(:id).to_i == user.try(:id).to_i }
      rescue StandardError
        false
      end

      def self.watcher?(user, work_package)
        Recipients.watcher_principals(work_package).any? { |watcher| watcher.try(:id).to_i == user.try(:id).to_i }
      rescue StandardError
        false
      end

      def self.shared?(user, work_package)
        if work_package.respond_to?(:members)
          Array(work_package.members).each do |member|
            principal = member.try(:principal) || member.try(:user) || member
            return true if holds?(principal, user)
          end
        end
        false
      rescue StandardError
        false
      end

      def self.mentioned?(user, journal)
        id = user.try(:id).to_i
        return false if id.zero?

        mentioned_ids(journal).include?(id)
      end

      def self.mentioned_ids(journal)
        notes = journal.try(:notes).to_s
        ids = notes.scan(/data-id=["'](\d+)["']/i).flatten
        ids.concat notes.scan(/user#(\d+)/).flatten
        ids.map(&:to_i).uniq
      end

      def self.notes?(journal)
        journal.try(:notes).to_s.strip.present?
      end

      def self.initial?(journal)
        return true if journal.respond_to?(:initial?) && journal.initial?
        return true if journal.try(:version).to_i == 1

        false
      end

      def self.detail_keys(journal)
        details = journal.try(:details) || journal.try(:get_changes) || {}
        Hash(details).keys.map(&:to_s)
      rescue StandardError
        []
      end
    end
  end
end
