require "minitest/autorun"
require "stringio"

require_relative "../framework/facet/migration_runner"

class MigrationRunnerTest < Minitest::Test
  class FakeEngine
    attr_reader :applied_versions, :events

    def initialize(applied_versions: [])
      @applied_versions = applied_versions.map(&:to_s)
      @events = []
    end

    def apply_entry(entry)
      @events << [:apply, entry[:version].to_s, entry[:name], entry[:up]]
      @applied_versions << entry[:version].to_s unless @applied_versions.include?(entry[:version].to_s)
    end

    def revert_entry(entry)
      @events << [:revert, entry[:version].to_s, entry[:name], entry[:down]]
      @applied_versions.delete(entry[:version].to_s)
    end

    def in_batch_transaction
      @events << [:begin_batch]
      yield
      @events << [:commit_batch]
    rescue StandardError
      @events << [:rollback_batch]
      raise
    end
  end

  def sample_entries
    [
      { version: "10", name: "010_add_slug", up: "up10", down: nil },
      { version: 1, name: "001_create_posts", up: "up1", down: "down1" },
      { version: "2", name: "002_create_comments", up: "up2", down: "down2" }
    ]
  end

  def test_run_up_sorts_numerically_and_applies_each_entry
    engine = FakeEngine.new
    out = StringIO.new

    Facet::MigrationRunner.run(sample_entries, command: :up, steps: nil, out: out, engine: engine)

    assert_equal [
      [:apply, "1", "001_create_posts", "up1"],
      [:apply, "2", "002_create_comments", "up2"],
      [:apply, "10", "010_add_slug", "up10"]
    ], engine.events
  end

  def test_run_down_reverts_latest_applied_entries_and_defaults_steps_to_one
    entries = [
      { version: 1, name: "001_create_posts", up: "up1", down: "down1" },
      { version: "2", name: "002_create_comments", up: "up2", down: "down2" },
      { version: 10, name: "010_create_tags", up: "up10", down: "down10" }
    ]
    engine = FakeEngine.new(applied_versions: %w[1 2 10])
    out = StringIO.new

    Facet::MigrationRunner.run(entries, command: :down, steps: nil, out: out, engine: engine)
    assert_equal [
      [:begin_batch],
      [:revert, "10", "010_create_tags", "down10"],
      [:commit_batch]
    ], engine.events

    engine.events.clear
    Facet::MigrationRunner.run(entries, command: :down, steps: 2, out: out, engine: engine)
    assert_equal [
      [:begin_batch],
      [:revert, "2", "002_create_comments", "down2"],
      [:revert, "1", "001_create_posts", "down1"],
      [:commit_batch]
    ], engine.events
  end

  def test_run_redo_reverts_descending_then_reapplies_ascending
    entries = [
      { version: 1, name: "001_posts", up: "up1", down: "down1" },
      { version: 2, name: "002_comments", up: "up2", down: "down2" },
      { version: 3, name: "003_pending", up: "up3", down: "down3" }
    ]
    engine = FakeEngine.new(applied_versions: %w[1 2])
    out = StringIO.new

    Facet::MigrationRunner.run(entries, command: :redo, steps: 2, out: out, engine: engine)

    assert_equal [
      [:begin_batch],
      [:revert, "2", "002_comments", "down2"],
      [:revert, "1", "001_posts", "down1"],
      [:apply, "1", "001_posts", "up1"],
      [:apply, "2", "002_comments", "up2"],
      [:commit_batch]
    ], engine.events
  end

  def test_run_status_formats_lines_to_out
    engine = FakeEngine.new(applied_versions: %w[1 99])
    out = StringIO.new

    Facet::MigrationRunner.run(sample_entries, command: :status, steps: nil, out: out, engine: engine)

    expected = <<~TEXT
      1\t001_create_posts\tapplied
      2\t002_create_comments\tpending
      10\t010_add_slug\tpending (no down)
      99\t(missing)\tapplied
    TEXT
    assert_equal expected, out.string
  end

  def test_run_unknown_command_raises_argument_error
    engine = FakeEngine.new
    out = StringIO.new

    error = assert_raises(ArgumentError) do
      Facet::MigrationRunner.run(sample_entries, command: :bogus, steps: nil, out: out, engine: engine)
    end
    assert_equal "Unknown migrate command: :bogus", error.message
  end

  def test_select_down_targets_raises_when_down_is_nil
    by_version = {
      "1" => { version: 1, name: "001_posts", up: "up1", down: nil }
    }

    error = assert_raises(RuntimeError) do
      Facet::MigrationRunner.select_down_targets(["1"], by_version, 1)
    end
    assert_equal "001_posts: has no down migration", error.message
  end
end
