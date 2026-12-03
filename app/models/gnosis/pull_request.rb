# frozen_string_literal: true

module Gnosis
  class PullRequest < ApplicationRecord
    belongs_to :issue
    has_many :pull_request_deployments, dependent: :destroy

    validates :url, uniqueness: true

    before_save { self.repository = RepositorySlug.from_url(url) }

    scope :open, -> { where(state: %w[open draft]) }
    scope :merged, -> { where(state: 'merged') }

    def self.auto_create_or_update(issue, webhook_params)
      create_or_update_from_webhook(issue, webhook_params)
    rescue ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid => e
      raise unless url_taken?(e)

      # GitHub sends several events at once when a PR is opened (e.g. `opened`
      # and `review_requested`). A concurrent request created the record between
      # our lookup and our insert, so run again to update it instead.
      create_or_update_from_webhook(issue, webhook_params)
    end

    def self.create_or_update_from_webhook(issue, webhook_params)
      pull_request_data = webhook_params[:pull_request]

      state = pull_request_data[:merged] ? 'merged' : pull_request_data[:state]
      state = 'draft' if state == 'open' && pull_request_data[:draft]

      pr = PullRequest.find_or_initialize_by(url: pull_request_data[:html_url])
      github_updated_at = pull_request_data[:updated_at] && Time.zone.parse(pull_request_data[:updated_at].to_s)
      return if stale_webhook?(pr, github_updated_at, merged: pull_request_data[:merged])

      pr.update!(state: state,
                 url: pull_request_data[:html_url],
                 title: pull_request_data[:title],
                 source_branch: pull_request_data[:head][:ref],
                 target_branch: pull_request_data[:base][:ref],
                 was_merged: pull_request_data[:merged],
                 merge_commit_sha: pull_request_data[:merged] ? pull_request_data[:merge_commit_sha] : nil,
                 head_sha: pull_request_data[:head][:sha],
                 github_updated_at: [github_updated_at, pr.github_updated_at].compact.max,
                 issue: issue)
    end

    def self.url_taken?(error)
      error.is_a?(ActiveRecord::RecordNotUnique) || error.record.errors.of_kind?(:url, :taken)
    end

    def self.stale_webhook?(pull_request, github_updated_at, merged: false)
      # A merge is terminal and authoritative: it must always win, even when it
      # shares an `updated_at` second with an earlier webhook (e.g. a draft update).
      return false if merged
      return false unless pull_request.persisted? && github_updated_at && pull_request.github_updated_at.present?

      github_updated_at <= pull_request.github_updated_at
    end
  end
end
