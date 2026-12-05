require "minitest/autorun"
require "json"
require "open3"
require "sqlite3"
require "tmpdir"

class JobsRuntimeTest < Minitest::Test
  def setup
    @directory = Dir.mktmpdir("facet-jobs-runtime")
    @database = SQLite3::Database.new(File.join(@directory, "jobs.sqlite3"))
    @database.execute_batch(File.read(File.expand_path("../framework/facet/jobs/schema/sqlite.sql", __dir__)))
  end

  def teardown
    @database&.close
    FileUtils.remove_entry(@directory)
  end

  def test_enqueue_accepts_json_objects_and_fails_before_sql_on_invalid_input
    require_relative "../framework/facet/jobs"
    handlers = {"deliver" => ->(_operations, _arguments) {}}
    queue = Facet::Jobs::Queue.new(@database, handlers)
    time = Time.at(123, 456_000)
    values = {"messages" => [{"body" => "hello"}, false, nil, 9, 1.5], "enabled" => true}

    id = queue.enqueue("deliver", values, available_at: time)
    arguments, available_at = @database.execute("SELECT arguments_json, available_at FROM facet_jobs WHERE id = ?", [id]).first
    assert_equal values, JSON.parse(arguments)
    assert_equal 123_456, available_at

    @database.execute("DROP TABLE facet_jobs")
    assert_raises(ArgumentError) { queue.enqueue("unknown", {}) }
    assert_raises(ArgumentError) { queue.enqueue(:deliver, {}) }
    assert_raises(ArgumentError) { queue.enqueue("deliver", []) }
    assert_raises(ArgumentError) { queue.enqueue("deliver", {"nested" => [{key: "value"}]}) }
    assert_raises(ArgumentError) { queue.enqueue("deliver", {"number" => Float::INFINITY}) }
    assert_raises(ArgumentError) { queue.enqueue("deliver", {"object" => Object.new}) }
    recursive = {}
    recursive["self"] = recursive
    assert_raises(ArgumentError) { queue.enqueue("deliver", recursive) }
  end

  def test_a_worker_can_neither_renew_nor_finish_after_expiring_while_waiting_for_the_lock
    require_relative "../framework/facet/jobs/store"
    now = 100
    store = Facet::Jobs::Store.new(@database, clock: -> { now })
    id = store.enqueue("deliver", "{}", now: 100, available_at: 100)
    claim = store.claim(lease_ms: 50)

    SQLite3::Database.new(@database.filename) do |blocker|
      @database.busy_handler do
        now = 150
        blocker.execute("COMMIT")
        true
      end
      mutations = [
        -> { store.renew(claim, lease_ms: 50) },
        -> { store.succeed(claim) },
        -> { store.fail(claim, "late") }
      ]
      mutations.each do |mutate|
        now = 149
        blocker.execute("BEGIN IMMEDIATE")
        refute mutate.call
        assert_equal 150, now, "mutation must have waited for the lock"
      end
    end
    assert_equal [[id, "running", 150]], @database.execute("SELECT id, status, lease_expires_at FROM facet_jobs")
  end

  def test_shutdown_stops_a_new_claim_waiting_for_the_writer_lock
    require_relative "../framework/facet/jobs/store"
    store = Facet::Jobs::Store.new(@database, clock: -> { 100 })
    id = store.enqueue("deliver", "{}", now: 100, available_at: 100)
    stopping = false
    SQLite3::Database.new(@database.filename) do |blocker|
      blocker.execute("BEGIN IMMEDIATE")
      @database.busy_handler do
        stopping = true
        blocker.execute("COMMIT")
        true
      end

      assert_nil store.claim(lease_ms: 50, stopping: -> { stopping })
    end

    assert stopping
    assert_equal [[id, "queued", 0]], @database.execute("SELECT id, status, attempt FROM facet_jobs")
  end

  def test_worker_handles_success_retry_and_a_removed_handler
    require_relative "../framework/facet/jobs"
    store = Facet::Jobs::Store.new(@database)
    outcomes = []
    handlers = {
      "record" => ->(operations, arguments) { operations << arguments },
      "retry" => ->(_operations, arguments) { raise arguments["private"] }
    }
    queue = Facet::Jobs::Queue.new(@database, handlers)
    values = {"private" => "secret payload"}
    success = queue.enqueue("record", values)
    retrying = queue.enqueue("retry", values)
    removed = store.enqueue("missing", "{}", now: 0, available_at: 0)
    worker = Facet::Jobs::Worker.new(store, handlers, outcomes, poll_seconds: 1, lease_seconds: 60, renew_seconds: 15)

    started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    3.times { assert worker.work_once }
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at, :<, 2
    refute worker.work_once
    assert_equal [values], outcomes
    assert_equal [
      [success, "succeeded", 1, ""],
      [retrying, "queued", 1, "Handler raised RuntimeError"],
      [removed, "failed", 1, "Job handler is not registered"]
    ], @database.execute("SELECT id, status, attempt, last_error FROM facet_jobs ORDER BY id")
  end

  def test_worker_discards_corrupt_arguments_and_keeps_processing
    require_relative "../framework/facet/jobs"
    store = Facet::Jobs::Store.new(@database)
    store.enqueue("record", nil, now: 0, available_at: 0)
    store.enqueue("record", "secret payload with invalid JSON", now: 0, available_at: 0)
    store.enqueue("record", '{"message":"valid"}', now: 0, available_at: 0)
    outcomes = []
    handlers = {"record" => ->(operations, arguments) { operations << arguments.fetch("message") }}
    worker = Facet::Jobs::Worker.new(store, handlers, outcomes, poll_seconds: 1, lease_seconds: 60, renew_seconds: 15)

    3.times { assert worker.work_once }
    assert_equal ["valid"], outcomes
    assert_equal [
      ["failed", nil, "Job arguments are not a JSON object"],
      ["failed", nil, "Job arguments are not a JSON object"],
      ["succeeded", nil, ""]
    ], @database.execute("SELECT status, arguments_json, last_error FROM facet_jobs ORDER BY id")
  end

  def test_worker_does_not_start_a_handler_when_the_lease_expires_during_payload_preparation
    require_relative "../framework/facet/jobs"
    start = Facet::Jobs.now
    now = start
    store = Facet::Jobs::Store.new(@database, clock: -> { now })
    store.enqueue("record", '{"message":"valid"}', now: start, available_at: start)
    claim_job = store.method(:claim)
    store.define_singleton_method(:claim) do |**options|
      claim = claim_job.call(**options)
      claim.define_singleton_method(:arguments_json) do
        now = start + 60_000
        super()
      end
      claim
    end
    handlers = {"record" => ->(_operations, _arguments) { flunk "expired handler was started" }}
    worker = Facet::Jobs::Worker.new(store, handlers, nil, poll_seconds: 1, lease_seconds: 60, renew_seconds: 15)

    assert worker.work_once
    assert_equal start + 60_000, now
    assert_equal [["running", 1, start + 60_000]],
      @database.execute("SELECT status, attempt, lease_expires_at FROM facet_jobs")
  end

  def test_generated_commands_dispatch_before_http_startup
    require_relative "../framework/build_routes"
    FileUtils.mkdir_p(File.join(@directory, "build"))
    File.write(File.join(@directory, "application.rb"), <<~APP)
      module Application
        def self.operations(_build, _arguments)
          raise "HTTP must not start"
        end
      end
    APP
    BuildRoutes.new(@directory).run
    command = [RbConfig.ruby, "-I", File.expand_path("../framework", __dir__), File.join(@directory, "build", "server.rb")]
    [["worker"], ["jobs", "list"], ["jobs", "prune"]].each do |arguments|
      output, exit_status = Open3.capture2e(*command, *arguments)
      refute exit_status.success?
      assert_includes output, "Job commands require Application.jobs and Application.database(build, args)"
    end
  end

  def test_job_hooks_without_the_jobs_runtime_fail_as_unconfigured
    require_relative "../framework/build_routes"
    FileUtils.mkdir_p(File.join(@directory, "build"))
    File.write(File.join(@directory, "application.rb"), <<~APP)
      module Application
        def self.jobs
          {}
        end

        def self.database(_build, _arguments)
          raise "Database must not open"
        end

        def self.operations(_build, _arguments)
          raise "HTTP must not start"
        end
      end
    APP
    BuildRoutes.new(@directory).run
    command = [RbConfig.ruby, "-I", File.expand_path("../framework", __dir__), File.join(@directory, "build", "server.rb")]
    output, exit_status = Open3.capture2e(*command, "jobs", "list")
    refute exit_status.success?
    assert_includes output, 'require "facet/jobs"'
  end
end
