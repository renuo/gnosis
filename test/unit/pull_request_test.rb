# frozen_string_literal: true

require_relative '../test_helper'

class PullRequestTest < ActiveSupport::TestCase
  EARLIER = '2024-01-01T10:00:00Z'
  LATER = '2024-01-01T11:00:00Z'

  def setup
    @issue = Issue.find(1)
    @github_webhook_hash = {
      pull_request: {
        state: 'closed',
        html_url: 'https://github.com/aneshodza/test-repo/pull/17',
        title: 'Create something',
        head: {
          ref: 'feature/1-some-feature',
          sha: 'a3f1c2e9d8b7a6f5e4d3c2b1a0f9e8d7c6b5a4f3'
        },
        base: {
          ref: 'main'
        },
        merged: true,
        merge_commit_sha: '19a89f0050eacf201ccd058d5e28cddf2b035bfc',
        updated_at: LATER
      }
    }
  end

  def test_create_pull_request
    assert_difference('Gnosis::PullRequest.count', 1) do
      Gnosis::PullRequest.auto_create_or_update(@issue, @github_webhook_hash)
    end

    pr = Gnosis::PullRequest.last
    assert_equal 'merged', pr.state
    assert_equal Time.zone.parse(LATER), pr.github_updated_at
    assert_equal '19a89f0050eacf201ccd058d5e28cddf2b035bfc', pr.merge_commit_sha
    assert_equal 'a3f1c2e9d8b7a6f5e4d3c2b1a0f9e8d7c6b5a4f3', pr.head_sha
  end

  def test_open_pull_request_does_not_record_the_test_merge_commit
    webhook_hash = @github_webhook_hash.dup
    webhook_hash[:pull_request] = webhook_hash[:pull_request].merge(state: 'open', merged: false)

    Gnosis::PullRequest.auto_create_or_update(@issue, webhook_hash)

    assert_nil Gnosis::PullRequest.last.merge_commit_sha
  end

  def test_pull_request_closed_without_merging_does_not_record_the_test_merge_commit
    webhook_hash = @github_webhook_hash.dup
    webhook_hash[:pull_request] = webhook_hash[:pull_request].merge(state: 'closed', merged: false)

    Gnosis::PullRequest.auto_create_or_update(@issue, webhook_hash)

    assert_nil Gnosis::PullRequest.last.merge_commit_sha
  end

  def test_update_pull_request
    webhook_hash = @github_webhook_hash.dup
    webhook_hash[:pull_request] = webhook_hash[:pull_request].merge(state: 'open', merged: false, updated_at: EARLIER)

    Gnosis::PullRequest.auto_create_or_update(@issue, webhook_hash)
    webhook_hash[:pull_request] = webhook_hash[:pull_request].merge(state: 'closed', merged: false, updated_at: LATER)
    assert_difference('Gnosis::PullRequest.count', 0) do
      Gnosis::PullRequest.auto_create_or_update(@issue, webhook_hash)
    end

    pr = Gnosis::PullRequest.last
    assert_equal 'closed', pr.state
  end

  def test_no_duplicate_urls
    url = 'example.com'
    FactoryBot.create(:pull_request, url: url)

    assert_raises(ActiveRecord::RecordInvalid) { FactoryBot.create(:pull_request, url: url) }
  end

  def test_concurrent_creation_caught_by_validation_updates_the_existing_record
    existing = create_concurrently_created_pull_request

    assert_difference('Gnosis::PullRequest.count', 0) do
      Gnosis::PullRequest.auto_create_or_update(@issue, @github_webhook_hash)
    end

    assert_equal 'merged', existing.reload.state
  end

  def test_concurrent_creation_caught_by_unique_index_updates_the_existing_record
    existing = create_concurrently_created_pull_request
    # The concurrent request commits after our uniqueness validation ran.
    Gnosis::PullRequest.any_instance.stubs(:valid?).returns(true)

    assert_difference('Gnosis::PullRequest.count', 0) do
      Gnosis::PullRequest.auto_create_or_update(@issue, @github_webhook_hash)
    end

    assert_equal 'merged', existing.reload.state
  end

  def test_out_of_order_webhook_does_not_overwrite_a_newer_state
    Gnosis::PullRequest.auto_create_or_update(@issue, @github_webhook_hash) # merged, at LATER

    stale_hash = @github_webhook_hash.dup
    stale_hash[:pull_request] = stale_hash[:pull_request].merge(state: 'open', merged: false, updated_at: EARLIER)
    assert_difference('Gnosis::PullRequest.count', 0) do
      Gnosis::PullRequest.auto_create_or_update(@issue, stale_hash)
    end

    pr = Gnosis::PullRequest.last
    assert_equal 'merged', pr.state
  end

  def test_out_of_order_webhook_does_not_reopen_a_more_recently_closed_pull_request
    webhook_hash = @github_webhook_hash.dup
    webhook_hash[:pull_request] = webhook_hash[:pull_request].merge(state: 'closed', merged: false, updated_at: LATER)
    Gnosis::PullRequest.auto_create_or_update(@issue, webhook_hash)

    stale_hash = @github_webhook_hash.dup
    stale_hash[:pull_request] = stale_hash[:pull_request].merge(state: 'open', merged: false, updated_at: EARLIER)
    Gnosis::PullRequest.auto_create_or_update(@issue, stale_hash)

    pr = Gnosis::PullRequest.last
    assert_equal 'closed', pr.state
  end

  def test_merged_webhook_wins_over_a_draft_with_the_same_updated_at
    draft_hash = @github_webhook_hash.dup
    draft_hash[:pull_request] = draft_hash[:pull_request].merge(state: 'open', draft: true, merged: false,
                                                                merge_commit_sha: nil, updated_at: LATER)
    Gnosis::PullRequest.auto_create_or_update(@issue, draft_hash)
    assert_equal 'draft', Gnosis::PullRequest.last.state

    pr_hash = @github_webhook_hash.dup
    pr_hash[:pull_request] = pr_hash[:pull_request].merge(state: 'closed', draft: false, merged: true,
                                                          updated_at: LATER)

    # The merge happens in the same second as the last draft update, so both
    # webhooks carry the same `updated_at`. The merge must still be applied.
    assert_equal draft_hash[:pull_request][:updated_at], pr_hash[:pull_request][:updated_at]

    Gnosis::PullRequest.auto_create_or_update(@issue, pr_hash)

    pr = Gnosis::PullRequest.last
    assert_equal 'merged', pr.state
    assert pr.was_merged
  end

  def test_closed_draft_pull_request_state
    webhook_hash = @github_webhook_hash.dup
    webhook_hash[:pull_request] = webhook_hash[:pull_request].merge(state: 'closed', draft: true, merged: false)

    Gnosis::PullRequest.auto_create_or_update(@issue, webhook_hash)

    pr = Gnosis::PullRequest.find_by(url: webhook_hash[:pull_request][:html_url])
    assert_equal 'closed', pr.state
  end

  def test_stores_the_repository_of_its_url
    pr = FactoryBot.create(:pull_request, url: 'https://github.com/Renuo/Gnosis/pull/57')

    assert_equal 'renuo/gnosis', pr.repository
  end

  def test_has_no_repository_for_a_non_github_url
    pr = FactoryBot.create(:pull_request, url: 'example.com/1')

    assert_nil pr.repository
  end

  private

  # Simulates a concurrent webhook inserting the PR right after our lookup
  # found nothing: the first lookup misses, a retried lookup finds the record.
  def create_concurrently_created_pull_request
    url = @github_webhook_hash[:pull_request][:html_url]
    existing = FactoryBot.create(:pull_request, url: url, state: 'open', github_updated_at: EARLIER)
    Gnosis::PullRequest.stubs(:find_or_initialize_by).with(url: url)
                       .returns(Gnosis::PullRequest.new(url: url)).then.returns(existing)
    existing
  end
end
