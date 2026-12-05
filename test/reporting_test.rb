require "minitest/autorun"
require "json"
require_relative "../framework/facet/reporting"

class ReportingTest < Minitest::Test
  def test_default_level_filters_debug_and_emits_json_line
    config = Facet::Reporting::Config.new
    out, = capture_io do
      config.emit(:debug, "hidden", {})
      config.emit(:info, "request", {"status" => 200})
    end
    assert_equal [{"level" => "info", "event" => "request", "status" => 200}], out.lines.map { |line| JSON.parse(line) }
  end
  def test_levels_and_reserved_fields
    assert_raises(ArgumentError) { Facet::Reporting::Config.new(level: :trace) }
    config = Facet::Reporting::Config.new(level: "warn")
    out, = capture_io do
      config.emit(:info, "hidden", {})
      config.emit("warn", "notice", {"level" => "fake", :event => "fake"})
      config.emit(:error, "failure", {})
    end
    assert_equal [{"level" => "warn", "event" => "notice"}, {"level" => "error", "event" => "failure"}], out.lines.map { |line| JSON.parse(line) }
  end

  def test_reporter_gets_original_exception_and_failure_is_isolated
    original = RuntimeError.new("private")
    seen = nil
    config = Facet::Reporting::Config.new(reporter: ->(error, context) { seen = [error, context]; raise "secret" })
    out, = capture_io { config.report(original, {"route" => "/posts"}) }
    assert_same original, seen[0]
    assert_equal({"route" => "/posts"}, seen[1])
    assert_equal({"level" => "error", "event" => "reporter_failed"}, JSON.parse(out))
    refute_includes out, "secret"
    Facet::Reporting::Config.new.report(nil, {})
  end

  def test_query_allowlist_duplicates_utf8_and_limits
    config = Facet::Reporting::Config.new(query: {"/posts" => ["q", "tag"]})
    pairs = [["secret", "password"], ["q", "café"], ["tag", "a\n"], ["tag", "b"]] + Array.new(10) { ["tag", "c"] }
    values = config.query_values("/posts", pairs)
    assert_equal "café", values["q"]
    assert_equal ["a\n", "b"] + ["c"] * 6, values["tag"]
    assert_equal({}, config.query_values("/other", pairs))
    invalid = ("\xff".b + ("é" * 128).b)
    value = config.query_values("/posts", [["q", invalid]])["q"]
    assert_operator value.bytesize, :<=, 256
    assert value.valid_encoding?
    assert_equal "é" * 127, value
    assert_equal({}, Facet::Reporting::Config.new.query_values("/posts", pairs))
  end

  def test_query_allowlist_requires_string_routes_and_arrays_of_string_keys
    [{"/login" => "password_hint"}, {"/login" => [:password]}, {:login => ["hint"]}].each do |query|
      assert_raises(ArgumentError) { Facet::Reporting::Config.new(query: query) }
    end
  end

  def test_query_allowlist_owns_a_snapshot_of_the_routes_and_keys
    key = +"hint"
    keys = [key]
    query = {"/login" => keys}
    config = Facet::Reporting::Config.new(query: query)
    key.replace("password")
    keys << "cookie"
    query["/login"] = "hint_password_cookie"

    pairs = [["hint", "safe"], ["password", "private"], ["cookie", "private"]]
    assert_equal({"hint" => "safe"}, config.query_values("/login", pairs))
  end

  def test_configure_rejects_an_invalid_hook_result_and_keeps_the_previous_config
    previous = Facet::Reporting.config
    assert_raises(ArgumentError) { Facet::Reporting.configure({}) }
    assert_same previous, Facet::Reporting.config
  ensure
    Facet::Reporting.configure(previous)
  end

  def test_query_total_cap_includes_keys
    keys = Array.new(1000) { |i| "key#{i}" }
    config = Facet::Reporting::Config.new(query: {"/" => keys})
    result = config.query_values("/", keys.map { |key| [key, ""] })
    assert_operator result.keys.sum(&:bytesize), :<=, 2048
  end
  def test_invalid_allowlisted_key_does_not_suppress_event
    key = "\xff".b
    config = Facet::Reporting::Config.new(query: {"/" => [key]})
    out, = capture_io do
      config.emit(:info, "request", {"query" => config.query_values("/", [[key, "v"]])})
    end
    assert_equal({"level" => "info", "event" => "request", "query" => {}}, JSON.parse(out))
  end
  def test_equivalent_valid_keys_share_duplicate_count
    utf8 = "café"
    binary = utf8.b
    config = Facet::Reporting::Config.new(query: {"/" => [utf8, binary]})
    assert_equal({"café" => ["a", "b", "c"]}, config.query_values("/", [[utf8, "a"], [binary, "b"], [utf8, "c"]]))
  end
end
