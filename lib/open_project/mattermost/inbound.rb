# frozen_string_literal: true

module OpenProject
  module Mattermost
    # Reads replies on cards the bot already created and adds them as work
    # package comments. The comment is then delivered to the other threads,
    # never back to the channel or DM the person just typed in.
    class Inbound
      def self.record_for(journal)
        return unless journal.try(:id)
        return unless defined?(::MattermostInboundPost)
        return unless ::MattermostInboundPost.table_exists?

        ::MattermostInboundPost.find_by(journal_id: journal.id)
      rescue StandardError
        nil
      end

      def self.stamp!(journal)
        mark = Thread.current[:mattermost_inbound]
        return unless mark.is_a?(Hash)
        return unless defined?(::MattermostInboundPost)

        row = mark[:row] || ::MattermostInboundPost.find_by(mm_post_id: mark[:post_id])
        return unless row

        row.update!(
          journal_id: journal.id,
          op_user_id: journal.try(:user_id) || row.op_user_id,
          channel_id: mark[:channel_id] || row.channel_id
        )
      rescue StandardError => e
        Dispatcher.log_error("stamp inbound journal #{journal.try(:id)}", e)
      end

      # True when this destination is the person who wrote the comment, or
      # the Mattermost thread they wrote it in.
      def self.echo?(dest, journal, inbound)
        author_id = journal.try(:user_id) || journal.try(:user).try(:id)
        if dest.kind == "dm"
          return true if author_id.present? && dest.op_user_id.to_i == author_id.to_i

          author_name = Recipients.username_for(journal.try(:user))
          return true if author_name.present? && dest.username.to_s.casecmp?(author_name)
        end
        inbound && inbound.try(:channel_id).present? && dest.channel_id == inbound.channel_id
      end

      def self.pull!
        return unless defined?(::Mattermost::BotConfig)
        return unless ::Mattermost::BotConfig.ready?
        return unless defined?(::MattermostChannelCursor) && ::MattermostChannelCursor.table_exists?

        client = ::Mattermost::BotConfig.client
        bot_id = client.me["id"]
        channels.each do |channel_id|
          pull_channel(client, channel_id, bot_id)
        end
      rescue StandardError => e
        Dispatcher.log_error("read threads", e)
      end

      def self.channels
        return [] unless defined?(::MattermostProjectSetting)

        ids = []
        ::MattermostProjectSetting.where(enabled: true).find_each do |setting|
          ids << setting.channel_id if setting.notify_group? && setting.channel_id.present?
          next unless setting.notify_users?
          next unless defined?(::MattermostWorkPackagePost)

          wp_ids = if defined?(::WorkPackage)
                     ::WorkPackage.where(project_id: setting.project_id).select(:id)
                   end
          next if wp_ids.nil?

          ids.concat ::MattermostWorkPackagePost.where(work_package_id: wp_ids).pluck(:channel_id)
        end
        ids.map { |id| id.to_s.strip.presence }.compact.uniq
      rescue StandardError => e
        Dispatcher.log_error("inbound channels", e)
        []
      end

      def self.pull_channel(client, channel_id, bot_id)
        cursor = ::MattermostChannelCursor.find_or_initialize_by(channel_id: channel_id)
        if cursor.new_record? || cursor.synced_at_ms.to_i <= 0
          cursor.synced_at_ms = (Time.now.to_f * 1000).to_i
          cursor.save!
          Dispatcher.log("inbound channel #{channel_id}: cursor set to now, history skipped")
          return
        end

        payload = client.channel_posts(channel_id, since_ms: cursor.synced_at_ms)
        posts = Hash(payload["posts"]).values
        posts.sort_by! { |post| post["create_at"].to_i }
        advanced = cursor.synced_at_ms.to_i
        posts.each do |post|
          outcome = import_post(client, post, bot_id)
          if outcome == :retry
            cursor.update!(synced_at_ms: advanced)
            return
          end
          created = post["create_at"].to_i
          advanced = created if created > advanced
        end
        cursor.update!(synced_at_ms: advanced)
      rescue StandardError => e
        Dispatcher.log_error("inbound channel #{channel_id}", e)
      end

      def self.import_post(client, post, bot_id)
        return :skip if post["id"].blank?
        return :skip if post["user_id"].to_s == bot_id.to_s
        return :skip if post["type"].present?
        return :skip if post.dig("props", "from_bot").present?
        return :skip if post["root_id"].blank? || post["root_id"] == post["id"]
        return :skip if ::MattermostInboundPost.exists?(mm_post_id: post["id"])

        message = post["message"].to_s.strip
        return :skip if message.blank?

        mapping = find_mapping(post["root_id"])
        unless mapping
          return :skip
        end

        work_package = mapping.work_package
        unless work_package
          Dispatcher.log("inbound post #{post['id']}: work package gone")
          return :skip
        end

        user = openproject_user(client, post["user_id"])
        unless user
          Dispatcher.log("inbound post #{post['id']}: no OpenProject user for Mattermost user #{post['user_id']}")
          return :skip
        end

        row = ::MattermostInboundPost.create!(
          mm_post_id: post["id"],
          channel_id: post["channel_id"],
          root_id: post["root_id"],
          mm_user_id: post["user_id"],
          work_package: work_package,
          op_user_id: user.id
        )
        saved = add_comment(work_package, user, message, row)
        unless saved
          row.destroy
          return :retry
        end

        journal = work_package.journals.order(:id).last if work_package.respond_to?(:journals)
        row.update!(journal_id: journal.id) if journal && row.journal_id.blank?
        Dispatcher.log("inbound WP ##{work_package.id} comment from OP user #{user.id} post #{post['id']}")
        :imported
      rescue StandardError => e
        Dispatcher.log_error("inbound post #{post['id']}", e)
        :retry
      end

      def self.find_mapping(root_id)
        return unless defined?(::MattermostWorkPackagePost)

        ::MattermostWorkPackagePost.find_by(root_id: root_id) ||
          ::MattermostWorkPackagePost.find_by(post_id: root_id)
      end

      def self.openproject_user(client, mm_user_id)
        return unless defined?(::User)

        profile = client.user(mm_user_id)
        login = profile["username"].to_s.strip
        email = profile["email"].to_s.strip.downcase
        user = nil
        if login.present?
          user = ::User.where("LOWER(login) = ?", login.downcase).first
        end
        if user.nil? && email.present?
          user = ::User.where("LOWER(mail) = ?", email).first
        end
        user
      rescue StandardError => e
        Dispatcher.log_error("inbound user #{mm_user_id}", e)
        nil
      end

      def self.add_comment(work_package, user, text, row)
        Thread.current[:mattermost_inbound] = {
          post_id: row.mm_post_id,
          channel_id: row.channel_id,
          row: row
        }
        run_as(user) { write_note(work_package, user, text) }
      ensure
        Thread.current[:mattermost_inbound] = nil
      end

      def self.run_as(user)
        if defined?(::User) && ::User.respond_to?(:execute_as)
          ::User.execute_as(user) { yield }
        else
          yield
        end
      end

      def self.write_note(work_package, user, text)
        if defined?(::WorkPackages::UpdateService)
          service = ::WorkPackages::UpdateService.new(user: user, model: work_package)
          result = invoke_update(service, text)
          if result.respond_to?(:success?)
            unless result.success?
              errors = result.respond_to?(:errors) ? result.errors.full_messages.join(", ") : "failed"
              Dispatcher.log("inbound comment rejected WP ##{work_package.id}: #{errors}")
              return false
            end
            return true
          end
          return true if result
        end

        work_package.journal_user = user if work_package.respond_to?(:journal_user=)
        work_package.journal_notes = text
        work_package.save
      rescue StandardError => e
        Dispatcher.log_error("inbound comment WP ##{work_package.id}", e)
        false
      end

      def self.invoke_update(service, text)
        service.call({ journal_notes: text, send_notifications: false })
      rescue ArgumentError
        service.call(journal_notes: text, send_notifications: false)
      end
    end
  end
end
