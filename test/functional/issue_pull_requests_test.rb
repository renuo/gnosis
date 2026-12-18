# frozen_string_literal: true

require_relative '../test_helper'

class IssuePullRequestsTest < ActionController::TestCase
  def setup
    @controller = IssuesController.new
    @request.session[:user_id] = 1 # admin
  end

  def test_pr_title_is_shown_as_text_not_markup
    pr = FactoryBot.create(:pull_request, issue_id: 1, title: '<b id="injected">Bold</b> move')

    get :show, params: { id: 1 }

    assert_response :success
    assert_select '#injected', 0
    assert_select "#pr-#{pr.id}", text: '<b id="injected">Bold</b> move'
  end

  def test_pr_url_cannot_break_out_of_the_link
    url = "https://github.com/renuo/gnosis/pull/1'><b id='injected'>x</b>"
    pr = FactoryBot.create(:pull_request, issue_id: 1, url: url)

    get :show, params: { id: 1 }

    assert_response :success
    assert_select '#injected', 0
    assert_select "#pr-#{pr.id}[href=?]", url
  end

  def test_deploy_branch_is_shown_as_text_not_markup
    pr = FactoryBot.create(:pull_request, issue_id: 1)
    deployment = FactoryBot.create(:pull_request_deployment, pull_request: pr,
                                                             deploy_branch: 'x/<b id="injected">branch</b>')

    get :show, params: { id: 1 }

    assert_response :success
    assert_select '#injected', 0
    assert_select "#deployment-#{deployment.id}", text: %r{x/<b id="injected">branch</b>}
  end

  def test_deployment_url_cannot_break_out_of_the_link
    url = "https://example.com/'><b id='injected'>x</b>"
    pr = FactoryBot.create(:pull_request, issue_id: 1)
    deployment = FactoryBot.create(:pull_request_deployment, pull_request: pr, url: url)

    get :show, params: { id: 1 }

    assert_response :success
    assert_select '#injected', 0
    assert_select "#deployment-#{deployment.id}[href=?]", url
  end
end
