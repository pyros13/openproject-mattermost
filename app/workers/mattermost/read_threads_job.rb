# frozen_string_literal: true

module Mattermost
  # Polls Mattermost threads the bot already posts in and turns replies
  # into work package comments. Reschedules itself so no Mattermost webhook
  # is required.
  class ReadThreadsJob < ApplicationJob
    queue_with_priority :notification

    def self.ensure_scheduled!
      return if scheduled?

      set(wait: 20.seconds).perform_later
    end

    def self.scheduled?
      return false unless defined?(GoodJob::Job)

      GoodJob::Job.where(job_class: name, finished_at: nil).exists?
    rescue StandardError
      false
    end

    def perform
      OpenProject::Mattermost::Inbound.pull!
    ensure
      self.class.set(wait: 30.seconds).perform_later
    end
  end
end
