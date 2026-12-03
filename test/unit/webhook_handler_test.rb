# frozen_string_literal: true

require_relative '../test_helper'

class WebhookHandlerTest < ActiveSupport::TestCase
  def setup
    @github_webhook_hash = {
      pull_request: {
        state: 'open',
        html_url: 'https://github.com/aneshodza/test-repo/pull/17',
        title: 'Create something',
        head: {
          ref: 'feature/1-some-feature'
        },
        base: {
          ref: 'main'
        },
        merged: false,
        merge_commit_sha: '19a89f0050eacf201ccd058d5e28cddf2b035bfc'
      }
    }

    @semaphore_webhook_hash = {
      workflow: {
        id: '5432cce0-196d-4898-9385-c1d670e4a9e9'
      },
      revision: {
        branch: {
          name: 'main',
          commit_range: 'one_hash...another_hash'
        }
      },
      pipeline: {
        result: 'passed',
        done_at: '2021-03-03T12:00:00Z'
      },
      organization: {
        name: 'aneshodza'
      },
      repository: {
        slug: 'aneshodza/test-repo'
      }
    }

    commit = Struct.new(:sha, :commit)
    comparison = Struct.new(:commits)
    Octokit::Client.any_instance.stubs(:compare).returns(
      comparison.new([commit.new('one_hash', { message: "Merge the feature\n\nLonger description" }),
                      commit.new('another_hash', { message: 'Bump rails from 8.0.1 to 8.0.2 (#12)' })])
    )

    @pull_request = FactoryBot.create(:pull_request, merge_commit_sha: 'one_hash')
  end

  def test_handle_github_creates_pull_request_for_existing_issue
    assert_difference('Gnosis::PullRequest.count', 1) do
      Gnosis::WebhookHandler.new.handle_github(@github_webhook_hash)
    end
  end

  def test_handle_github_skips_when_no_issue_number_can_be_extracted
    @github_webhook_hash[:pull_request][:head][:ref] = 'feature/some-feature-no-issue'
    assert_no_difference('Gnosis::PullRequest.count') do
      Gnosis::WebhookHandler.new.handle_github(@github_webhook_hash)
    end
  end

  def test_handle_github_skips_when_extracted_issue_does_not_exist
    @github_webhook_hash[:pull_request][:head][:ref] = 'feature/999999-no-such-issue'
    assert_no_difference('Gnosis::PullRequest.count') do
      Gnosis::WebhookHandler.new.handle_github(@github_webhook_hash)
    end
  end

  def test_handle_semaphore_creates_deployment_for_compared_commit
    assert_difference('Gnosis::PullRequestDeployment.count', 1) do
      Gnosis::WebhookHandler.new.handle_semaphore(@semaphore_webhook_hash)
    end

    deployment = Gnosis::PullRequestDeployment.last
    assert_equal @pull_request.id, deployment.pull_request_id
    assert_equal 'main', deployment.deploy_branch
    assert deployment.has_passed
    assert_equal 'https://aneshodza.semaphoreci.com/workflows/5432cce0-196d-4898-9385-c1d670e4a9e9/', deployment.url
    assert_equal Time.zone.parse('2021-03-03T12:00:00Z'), deployment.ci_date
  end

  def test_handle_semaphore_creates_deployment_for_the_head_of_an_open_pull_request
    review_app_pull_request = FactoryBot.create(:pull_request, state: 'open', was_merged: false,
                                                               head_sha: 'another_hash', merge_commit_sha: nil)
    @semaphore_webhook_hash[:revision][:branch][:name] = 'feature/1-some-feature'

    Gnosis::WebhookHandler.new.handle_semaphore(@semaphore_webhook_hash)

    deployment = Gnosis::PullRequestDeployment.find_by!(pull_request: review_app_pull_request)
    assert_equal 'feature/1-some-feature', deployment.deploy_branch
  end

  def test_handle_semaphore_creates_deployment_for_the_head_of_a_draft_pull_request
    review_app_pull_request = FactoryBot.create(:pull_request, state: 'draft', was_merged: false,
                                                               head_sha: 'another_hash', merge_commit_sha: nil)

    Gnosis::WebhookHandler.new.handle_semaphore(@semaphore_webhook_hash)

    assert Gnosis::PullRequestDeployment.exists?(pull_request: review_app_pull_request)
  end

  def test_handle_semaphore_ignores_the_merge_commit_of_a_pull_request_that_is_not_merged
    @pull_request.update!(state: 'open', was_merged: false, head_sha: 'unrelated_hash')

    assert_no_difference('Gnosis::PullRequestDeployment.count') do
      Gnosis::WebhookHandler.new.handle_semaphore(@semaphore_webhook_hash)
    end
  end

  def test_handle_semaphore_ignores_the_head_of_a_merged_pull_request
    @pull_request.update!(merge_commit_sha: 'unrelated_hash', head_sha: 'another_hash')

    assert_no_difference('Gnosis::PullRequestDeployment.count') do
      Gnosis::WebhookHandler.new.handle_semaphore(@semaphore_webhook_hash)
    end
  end

  def test_handle_semaphore_creates_a_deployment_for_every_open_pull_request_of_the_deployed_head
    into_main = FactoryBot.create(:pull_request, state: 'open', was_merged: false, merge_commit_sha: nil,
                                                 source_branch: 'hotfix/1-fix', target_branch: 'main',
                                                 head_sha: 'another_hash')
    into_develop = FactoryBot.create(:pull_request, state: 'open', was_merged: false, merge_commit_sha: nil,
                                                    source_branch: 'hotfix/1-fix', target_branch: 'develop',
                                                    head_sha: 'another_hash')

    Gnosis::WebhookHandler.new.handle_semaphore(@semaphore_webhook_hash)

    assert Gnosis::PullRequestDeployment.exists?(pull_request: into_main)
    assert Gnosis::PullRequestDeployment.exists?(pull_request: into_develop)
  end

  def test_handle_semaphore_creates_deployments_for_a_merged_pull_request_and_the_open_one_headed_by_its_merge
    release = FactoryBot.create(:pull_request, state: 'open', was_merged: false, merge_commit_sha: nil,
                                               source_branch: 'develop', target_branch: 'main',
                                               head_sha: @pull_request.merge_commit_sha)
    @semaphore_webhook_hash[:revision][:branch][:name] = 'develop'

    Gnosis::WebhookHandler.new.handle_semaphore(@semaphore_webhook_hash)

    assert Gnosis::PullRequestDeployment.exists?(pull_request: @pull_request)
    assert Gnosis::PullRequestDeployment.exists?(pull_request: release)
  end

  def test_handle_semaphore_records_a_failed_pipeline
    @semaphore_webhook_hash[:pipeline][:result] = 'failed'
    Gnosis::WebhookHandler.new.handle_semaphore(@semaphore_webhook_hash)

    assert_not Gnosis::PullRequestDeployment.last.has_passed
  end

  def test_handle_semaphore_skips_commits_without_a_known_pull_request
    Gnosis::PullRequest.destroy_all

    assert_no_difference('Gnosis::PullRequestDeployment.count') do
      Gnosis::WebhookHandler.new.handle_semaphore(@semaphore_webhook_hash)
    end
  end

  def test_handle_semaphore_logs_and_swallows_an_unknown_comparison
    Octokit::Client.any_instance.stubs(:compare).raises(Octokit::NotFound)
    Rails.logger.expects(:error).with(regexp_matches(/comparison not found/i))

    assert_no_difference('Gnosis::PullRequestDeployment.count') do
      assert_nothing_raised { Gnosis::WebhookHandler.new.handle_semaphore(@semaphore_webhook_hash) }
    end
  end

  def test_handle_semaphore_logs_and_swallows_a_rate_limit
    Octokit::Client.any_instance.stubs(:compare).raises(Octokit::TooManyRequests)
    Rails.logger.expects(:error).with(regexp_matches(/rate limit/i))

    assert_no_difference('Gnosis::PullRequestDeployment.count') do
      assert_nothing_raised { Gnosis::WebhookHandler.new.handle_semaphore(@semaphore_webhook_hash) }
    end
  end

  def test_handle_semaphore_records_the_deployment
    assert_difference('Gnosis::Deployment.count', 1) do
      Gnosis::WebhookHandler.new.handle_semaphore(@semaphore_webhook_hash)
    end

    deployment = Gnosis::Deployment.last
    assert_equal 'https://aneshodza.semaphoreci.com/workflows/5432cce0-196d-4898-9385-c1d670e4a9e9/', deployment.url
    assert_equal 'aneshodza/test-repo', deployment.repository
    assert_equal 'main', deployment.deploy_branch
    assert deployment.has_passed
    assert_equal Time.zone.parse('2021-03-03T12:00:00Z'), deployment.ci_date
  end

  def test_handle_semaphore_records_the_first_line_of_each_commit_message
    Gnosis::WebhookHandler.new.handle_semaphore(@semaphore_webhook_hash)

    commits = Gnosis::Deployment.last.commits.map { |commit| [commit.sha, commit.message] }
    assert_equal [['one_hash', 'Merge the feature'], ['another_hash', 'Bump rails from 8.0.1 to 8.0.2 (#12)']], commits
  end

  def test_handle_semaphore_records_a_deployment_without_any_ticket
    Gnosis::PullRequest.destroy_all

    assert_difference('Gnosis::Deployment.count', 1) do
      Gnosis::WebhookHandler.new.handle_semaphore(@semaphore_webhook_hash)
    end
    assert_equal 2, Gnosis::Deployment.last.commits.count
  end

  def test_handle_semaphore_redelivery_does_not_duplicate_the_deployment
    Gnosis::WebhookHandler.new.handle_semaphore(@semaphore_webhook_hash)

    assert_no_difference(['Gnosis::Deployment.count', 'Gnosis::DeploymentCommit.count']) do
      Gnosis::WebhookHandler.new.handle_semaphore(@semaphore_webhook_hash)
    end
  end

  def test_handle_semaphore_normalizes_the_repository_case
    @semaphore_webhook_hash[:repository][:slug] = 'AnesHodza/Test-Repo'
    Gnosis::WebhookHandler.new.handle_semaphore(@semaphore_webhook_hash)

    assert_equal 'aneshodza/test-repo', Gnosis::Deployment.last.repository
  end

  def test_handle_semaphore_keeps_the_deployment_when_the_comparison_fails
    Octokit::Client.any_instance.stubs(:compare).raises(Octokit::NotFound)

    assert_difference('Gnosis::Deployment.count', 1) do
      Gnosis::WebhookHandler.new.handle_semaphore(@semaphore_webhook_hash)
    end
    assert_empty Gnosis::Deployment.last.commits
  end
end
