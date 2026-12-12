require "minitest/autorun"
require "tmpdir"
$LOAD_PATH.unshift(File.expand_path("../framework", __dir__))
require "facet/environment"
require "facet/mail/configuration"

class EnvironmentTest < Minitest::Test
  def test_generic_lookup_uses_live_source_and_fetch_defaults
    values = {"CUSTOM" => "before", "EMPTY" => ""}
    environment = Facet::Environment.new(values)
    values["CUSTOM"] = "after"
    assert_equal "after", environment["CUSTOM"]
    assert_equal "", environment.fetch("EMPTY", "fallback")
    assert_nil environment.fetch("MISSING", nil)
    assert_equal "MISSING fallback", environment.fetch("MISSING") { |key| "#{key} fallback" }
    assert_raises(KeyError) { environment.fetch("MISSING") }
  end

  def test_mail_factory_reads_delivery_settings_lazily
    Dir.mktmpdir do |directory|
      values = {}
      environment = Facet::Environment.new(values)
      mailer = Facet::Mail.configure(mode: :preview, from: "default@example.org", environment: environment)
      values["FACET_MAIL_FROM"] = "sender@example.org"
      values["FACET_MAIL_PREVIEW_DIR"] = directory
      path = mailer.deliver(to: "reader@example.org", subject: "Hello", text: "Welcome")
      assert_includes File.read(path), "From: sender@example.org"
    end
  end
  def test_mail_mode_and_lazy_delivery_validation
    values = {}
    environment = Facet::Environment.new(values)
    assert_nil Facet::Mail.configure(mode: :off, environment: environment)
    assert_raises(ArgumentError) { Facet::Mail.configure(mode: :other, environment: environment) }
    mailer = Facet::Mail.configure(mode: :preview, environment: environment)
    values["FACET_MAIL_FROM"] = "Invalid <sender@example.org>"
    error = assert_raises(ArgumentError) { mailer.deliver(to: "reader@example.org", subject: "Hello", text: "Hi") }
    assert_equal "FACET_MAIL_FROM must be a bare ASCII email address", error.message
    values["FACET_MAIL_FROM"] = "sender@example.org"
    values["FACET_MAIL_PREVIEW_DIR"] = ""
    error = assert_raises(ArgumentError) { mailer.deliver(to: "reader@example.org", subject: "Hello", text: "Hi") }
    assert_equal "FACET_MAIL_PREVIEW_DIR must name a directory", error.message
  end
end
