require "minitest/autorun"
require_relative "../framework/facet"

class FormResponseTest < Minitest::Test
  RequestStub = Struct.new(:json) do
    def accepts_json?; json; end
  end

  def test_invalid_json_reports_errors_without_rendering_html
    errors = {"title" => ["Enter a title."], "body" => ["Enter a body."]}
    response = Facet::FormResponse.invalid(RequestStub.new(true), errors: errors) { raise "rendered" }
    assert_equal 422, response.code
    assert_equal({"errors" => errors}, JSON.parse(response.body))
  end
  def test_redirect_negotiates_location
    html = Facet::FormResponse.redirect(RequestStub.new(false), "/posts/17")
    json = Facet::FormResponse.redirect(RequestStub.new(true), "/posts/17")
    assert_equal 303, html.code
    assert_equal "/posts/17", html.location
    assert_equal 200, json.code
    assert_equal({"location" => "/posts/17"}, JSON.parse(json.body))
  end

  def test_invalid_html_renders_fragment
    fragment = Struct.new(:markup).new("<p>Try again</p>")
    response = Facet::FormResponse.invalid(RequestStub.new(false), errors: {}) { fragment }
    assert_equal 422, response.code
    assert_includes response.body, "<p>Try again</p>"
  end

end
