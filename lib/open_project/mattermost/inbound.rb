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

        ::MattermostInboundPost.find_by(journal_id: journal.id) ||
          find_by_journal_list(journal.id)
      rescue StandardError
        nil
      end

      def self.find_by_journal_list(journal_id)
        return unless ::MattermostInboundPost.column_exists?(:journal_ids)

        token = ",#{journal_id},"
        ::MattermostInboundPost.where("journal_ids LIKE ?", "%#{token}%").first
      rescue StandardError
        nil
      end

      def self.stamp!(journal)
        mark = Thread.current[:mattermost_inbound]
        return unless mark.is_a?(Hash)
        return unless defined?(::MattermostInboundPost)

        row = mark[:row] || ::MattermostInboundPost.find_by(mm_post_id: mark[:post_id])
        return unless row

        row.update!(inbound_journal_attrs(row, journal.id, mark))
      rescue StandardError => e
        Dispatcher.log_error("stamp inbound journal #{journal.try(:id)}", e)
      end

      def self.inbound_journal_attrs(row, journal_id, mark)
        attrs = {
          op_user_id: mark[:user_id] || row.op_user_id,
          channel_id: mark[:channel_id] || row.channel_id
        }
        ids = remembered_ids(row)
        ids << journal_id.to_s unless ids.include?(journal_id.to_s)
        attrs[:journal_id] = ids.first
        attrs[:journal_ids] = ",#{ids.join(',')}," if row.has_attribute?(:journal_ids)
        attrs
      end

      def self.remembered_ids(row)
        ids = []
        ids << row.journal_id.to_s if row.journal_id.present?
        if row.has_attribute?(:journal_ids)
          ids.concat row.journal_ids.to_s.split(",").reject(&:blank?)
        end
        ids.uniq
      end

      # True only for the Mattermost thread the person just typed in.
      # Their own card still receives status and field updates.
      def self.echo?(dest, _journal, inbound)
        inbound && inbound.try(:channel_id).present? && dest.channel_id == inbound.channel_id
      end

      def self.author_destination?(dest, journal)
        return false unless dest.try(:kind).to_s == "dm"

        author_id = journal.try(:user_id) || journal.try(:user).try(:id)
        return true if author_id.present? && dest.op_user_id.to_i == author_id.to_i

        author_name = Recipients.username_for(journal.try(:user))
        author_name.present? && dest.username.to_s.casecmp?(author_name)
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
        files = post_files(client, post)
        return :skip if message.blank? && files.empty?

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
        saved = add_activity(work_package, user, message, files, row)
        unless saved
          row.destroy
          return :retry
        end

        Dispatcher.log(
          "inbound WP ##{work_package.id} from OP user #{user.id} post #{post['id']} files=#{files.size}"
        )
        :imported
      rescue StandardError => e
        Dispatcher.log_error("inbound post #{post['id']}", e)
        :retry
      end

      def self.post_files(client, post)
        listed = Array(post.dig("metadata", "files"))
        if listed.empty?
          listed = Array(post["file_ids"]).map { |id| { "id" => id } }
        end
        listed.filter_map do |info|
          info = info.stringify_keys if info.respond_to?(:stringify_keys)
          id = info["id"].to_s
          next if id.blank?

          if info["name"].blank?
            begin
              info = client.file_info(id)
            rescue StandardError => e
              Dispatcher.log_error("inbound file info #{id}", e)
              info = { "id" => id, "name" => "file" }
            end
          end
          info
        end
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

      def self.add_activity(work_package, user, text, files, row)
        Thread.current[:mattermost_inbound] = {
          post_id: row.mm_post_id,
          channel_id: row.channel_id,
          user_id: user.id,
          row: row
        }
        noted = text.present? ? run_as(user) { write_note(work_package, user, text) } : true
        return false unless noted

        files.each do |info|
          run_as(user) { attach_file(work_package, user, info) }
        end
        true
      ensure
        Thread.current[:mattermost_inbound] = nil
      end

      def self.attach_file(work_package, user, info)
        name = File.basename(info["name"].to_s)
        name = "file" if name.blank? || name == "." || name == ".."
        bytes = ::Mattermost::BotConfig.client.download_file(info["id"])
        return if bytes.blank?

        ext = File.extname(name)
        tmp = nil
        tmp = Tempfile.new(["mattermost", ext])
        tmp.binmode
        tmp.write(bytes)
        tmp.rewind
        uploaded = uploaded_file(tmp, name, info["mime_type"])
        saved = create_attachment(work_package, user, uploaded, name, info["mime_type"])
        Dispatcher.log("inbound file WP ##{work_package.id} #{name} saved=#{saved}")
        saved
      rescue StandardError => e
        Dispatcher.log_error("inbound file WP ##{work_package.id} #{info['name']}", e)
        false
      ensure
        tmp&.close!
      end

      def self.uploaded_file(tempfile, name, mime)
        if defined?(ActionDispatch::Http::UploadedFile)
          ActionDispatch::Http::UploadedFile.new(
            tempfile: tempfile,
            filename: name,
            type: mime.presence || "application/octet-stream"
          )
        else
          tempfile
        end
      end

      def self.create_attachment(work_package, user, file, name, mime)
        if defined?(::Attachments::CreateService)
          result = invoke_attachment(work_package, user, file, name, mime)
          if result.respond_to?(:success?)
            unless result.success?
              errors = result.respond_to?(:errors) ? result.errors.full_messages.join(", ") : "failed"
              Dispatcher.log("inbound file rejected WP ##{work_package.id}: #{errors}")
              return false
            end
            return true
          end
          return true if result
        end

        attachment = ::Attachment.new(container: work_package, author: user, filename: name, content_type: mime)
        attachment.file = file
        attachment.save
      rescue StandardError => e
        Dispatcher.log_error("inbound attachment WP ##{work_package.id}", e)
        false
      end

      def self.invoke_attachment(work_package, user, file, name, mime)
        args = {
          file: file,
          filename: name,
          content_type: mime,
          description: "",
          container: work_package
        }
        service = begin
          ::Attachments::CreateService.new(user: user, container: work_package)
        rescue ArgumentError
          ::Attachments::CreateService.new(user: user)
        end
        service.call(args)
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
