require "minitest/autorun"
require "json"
require "open3"
require "sqlite3"
require "timeout"
require "tmpdir"
require_relative "../framework/facet/reporting"

class JobsRuntimeTest < Minitest::Test
  class BusyObservingDatabase
    attr_reader :timeouts

    def initialize(database)
      @database = database
      @timeouts = Queue.new
      @database.busy_timeout = 15
    end

    def execute(sql, parameters)
      @database.execute(sql, parameters)
    rescue SQLite3::BusyException
      @timeouts << true
      raise
    end
  end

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

  def test_worker_preserves_store_errors_when_sqlite_is_unloaded
    script = <<~'RUBY'
      require 'timeout'
      require 'facet/jobs/worker'
      abort 'the test requires SQLite to be unloaded' if defined?(SQLite3)

      def expect_original_error(failure)
        yield
        abort 'expected the store to raise'
      rescue StandardError => error
        raise unless error.equal?(failure)
      end

      failure = RuntimeError.new('database connection lost')
      timing = { poll_seconds: 0.05, lease_seconds: 1, renew_seconds: 0.01 }
      store = Object.new
      store.define_singleton_method(:claim) { |**| raise failure }
      worker = Facet::Jobs::Worker.new(store, {}, nil, timing)
      expect_original_error(failure) { worker.work_once }

      renewed = Queue.new
      claim = Facet::Jobs::Store::Claim.new(1, ['example', '{}', 1], 'lease', 1_000)
      store.define_singleton_method(:claim) { |**| claim }
      store.define_singleton_method(:expired?) { |_| false }
      store.define_singleton_method(:renew) do |*_, **|
        renewed << true
        raise failure
      end
      handlers = { 'example' => ->(*) { Timeout.timeout(3) { renewed.pop } } }
      worker = Facet::Jobs::Worker.new(store, handlers, nil, timing)
      expect_original_error(failure) { worker.work_once }
    RUBY
    framework = File.expand_path('../framework', __dir__)
    output, status = Open3.capture2e(RbConfig.ruby, '-I', framework, '-e', script)
    assert status.success?, output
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

  def test_shutdown_rolls_back_a_claim_when_stopped_during_its_update
    require_relative "../framework/facet/jobs"
    store = Facet::Jobs::Store.new(@database)
    store.enqueue("record", "{}", now: 0, available_at: 0)
    outcomes = []
    handlers = {"record" => ->(operations, _args) { operations << "ran" }}
    worker = Facet::Jobs::Worker.new(store, handlers, outcomes, poll_seconds: 1, lease_seconds: 60, renew_seconds: 15)
    stopped = false
    @database.create_function("stop_worker", 0) do |call|
      stopped = true
      worker.stop
      call.result = 0
    end
    @database.execute(<<~SQL)
      CREATE TRIGGER stop_on_claim BEFORE UPDATE OF status ON facet_jobs
      WHEN OLD.status = 'queued' AND NEW.status = 'running'
      BEGIN
        SELECT stop_worker();
      END
    SQL

    refute worker.work_once
    assert stopped
    assert_empty outcomes
    assert_equal [["queued", 0, nil]], @database.execute("SELECT status, attempt, token FROM facet_jobs")
  end

  def test_idle_worker_stops_without_waiting_for_its_long_poll_interval
    require_relative "../framework/facet/jobs"
    poll_queries = []
    @database.trace { |sql| poll_queries << sql if sql.start_with?("SELECT id FROM facet_jobs") }
    store = Facet::Jobs::Store.new(@database)
    worker = Facet::Jobs::Worker.new(store, {}, nil, poll_seconds: 10, lease_seconds: 60, renew_seconds: 15)
    thread = async { worker.run }
    wait_for { thread.status == "sleep" }
    sleep 0.15

    worker.stop
    assert thread.join(1), "worker did not wake when asked to stop"
    assert_equal 1, poll_queries.length
  ensure
    thread&.kill
    thread&.join
  end

  def test_worker_polls_again_after_a_claim_hits_a_real_sqlite_busy_timeout
    require_relative "../framework/facet/jobs"
    database = BusyObservingDatabase.new(@database)
    store = Facet::Jobs::Store.new(database)
    store.enqueue("record", "{}", now: 0, available_at: 0)
    ran = Queue.new
    handlers = {"record" => ->(_operations, _args) { ran << true }}
    worker = Facet::Jobs::Worker.new(store, handlers, nil, poll_seconds: 0.02, lease_seconds: 60, renew_seconds: 15)

    SQLite3::Database.new(@database.filename) do |writer|
      writer.execute("BEGIN IMMEDIATE")
      thread = async { worker.run }
      wait_for { !database.timeouts.empty? }
      writer.execute("COMMIT")

      wait_for { !ran.empty? || !thread.alive? }
      worker.stop
      assert thread.join(3)
      assert_equal true, ran.pop(true)
    ensure
      thread.kill.join if thread&.alive?
    end
    assert_equal [["succeeded", 1]], @database.execute("SELECT status, attempt FROM facet_jobs")
  end

  def test_busy_renewal_retries_and_acknowledges_the_committed_side_effect
    require_relative "../framework/facet/jobs"
    @database.execute("CREATE TABLE effects (message TEXT)")
    database = BusyObservingDatabase.new(@database)
    now = 1_000
    store = Facet::Jobs::Store.new(database, clock: -> { now })
    store.enqueue("record", "{}", now: 0, available_at: 0)
    committed = Queue.new
    finish = Queue.new
    handlers = {"record" => ->(operations, _args) {
      operations.execute("INSERT INTO effects VALUES ('delivered')")
      committed << true
      finish.pop
    }}

    SQLite3::Database.new(@database.filename) do |operations|
      operations.busy_timeout = 1_000
      SQLite3::Database.new(@database.filename) do |writer|
        writer.busy_timeout = 1_000
        worker = Facet::Jobs::Worker.new(store, handlers, operations, poll_seconds: 0.02, lease_seconds: 0.2, renew_seconds: 0.02)
        thread = async { worker.work_once }
        wait_for { !committed.empty? }
        writer.execute("BEGIN IMMEDIATE")
        original_deadline = writer.get_first_value("SELECT lease_expires_at FROM facet_jobs")
        wait_for { !database.timeouts.empty? }
        now += 100
        writer.execute("COMMIT")

        wait_for { writer.get_first_value("SELECT lease_expires_at FROM facet_jobs") > original_deadline }
        now = original_deadline
        finish << true
        assert thread.join(3)
      ensure
        finish << true
        thread.kill.join if thread&.alive?
      end
    end
    assert_equal [["delivered"]], @database.execute("SELECT message FROM effects")
    assert_equal [["succeeded", 1]], @database.execute("SELECT status, attempt FROM facet_jobs")
  end

  def test_busy_acknowledgement_retries_without_running_the_handler_twice
    require_relative "../framework/facet/jobs"
    @database.execute("CREATE TABLE effects (message TEXT)")
    database = BusyObservingDatabase.new(@database)
    store = Facet::Jobs::Store.new(database)
    store.enqueue("record", "{}", now: 0, available_at: 0)

    SQLite3::Database.new(@database.filename) do |writer|
      handlers = {"record" => ->(operations, _args) {
        operations.execute("INSERT INTO effects VALUES ('delivered')")
        operations.execute("BEGIN IMMEDIATE")
      }}
      worker = Facet::Jobs::Worker.new(store, handlers, writer, poll_seconds: 0.02, lease_seconds: 60, renew_seconds: 15)
      thread = async { worker.work_once }
      wait_for { !database.timeouts.empty? }
      writer.execute("COMMIT")

      assert thread.join(3)
    ensure
      thread.kill.join if thread&.alive?
    end
    assert_equal [["delivered"]], @database.execute("SELECT message FROM effects")
    assert_equal [["succeeded", 1]], @database.execute("SELECT status, attempt FROM facet_jobs")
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

    reports = []
    reporter = ->(error, context) do
      reports << [error, context]
      raise NotImplementedError, "reporter private payload"
    end
    with_reporting(reporter) do
      output, errors = capture_io { 3.times { assert worker.work_once } }
      assert_empty errors
      records = output.lines.map { |line| JSON.parse(line) }
      assert_equal %w[job reporter_failed job reporter_failed], records.map { |record| record["event"] }
      assert_equal [[nil, "invalid_arguments"], [nil, "invalid_arguments"]],
        reports.map { |error, context| [error, context["failure_reason"]] }
      refute_includes output, "private payload"
      refute_includes output, "secret payload"
    end
    assert_equal ["valid"], outcomes
    assert_equal [
      ["failed", nil, "Job arguments are not a JSON object"],
      ["failed", nil, "Job arguments are not a JSON object"],
      ["succeeded", nil, ""]
    ], @database.execute("SELECT status, arguments_json, last_error FROM facet_jobs ORDER BY id")
  end

  def test_worker_leaves_attempt_reporting_to_recovery_when_acknowledgement_is_stale
    require_relative "../framework/facet/jobs"
    now = 100
    store = Facet::Jobs::Store.new(@database, clock: -> { now })
    id = store.enqueue("record", "{}", now: now, available_at: now)
    handlers = {"record" => ->(_operations, _arguments) { now += 50 }}
    worker = Facet::Jobs::Worker.new(store, handlers, nil, poll_seconds: 1, lease_seconds: 0.05, renew_seconds: 0.02)
    with_reporting(->(_error, _context) { flunk "unexpected reporter call" }, level: :debug) do
      output, = capture_io { assert worker.work_once }
      assert_empty output
      assert_equal [["running", 1]], @database.execute("SELECT status, attempt FROM facet_jobs")

      output, = capture_io do
        refute worker.work_once
        refute worker.work_once
      end
      assert_equal ["warn", "job", id, 1, "retry", nil, "lease_expired"],
        JSON.parse(output).values_at("level", "event", "job_id", "attempt", "outcome", "duration_ms", "failure_reason")
    end
  end

  def test_worker_command_reports_a_renewal_failure_and_exits_without_raw_exception_output
    require_relative "../framework/facet/jobs"
    queue = Facet::Jobs::Store.new(@database)
    queue.enqueue("record", "{}", now: 0, available_at: 0)
    failure = IOError.new("private renewal payload")
    renewal_failed = Queue.new
    database = @database
    execute = database.method(:execute)
    database.define_singleton_method(:execute) do |sql, parameters|
      if sql.start_with?("UPDATE facet_jobs SET lease_expires_at")
        renewal_failed << true
        raise failure
      end
      execute.call(sql, parameters)
    end
    handlers = {"record" => ->(_operations, _arguments) { renewal_failed.pop }}
    reports = []
    with_reporting(->(error, context) { reports << [error, context]; raise "private reporter payload" }) do
      keys = %w[FACET_JOBS_LEASE_SECONDS FACET_JOBS_RENEW_SECONDS]
      previous = ENV.values_at(*keys)
      term = Signal.trap("TERM", "DEFAULT")
      interrupt = Signal.trap("INT", "DEFAULT")
      begin
        ENV[keys[0]] = "1"
        ENV[keys[1]] = "0.01"
        output, errors = capture_io do
          status = assert_raises(SystemExit) do
            Timeout.timeout(3) { Facet::Jobs.run_command(["worker"], ->(_args) { database }, -> { handlers }, ->(_args) {}) }
          end
          refute status.success?
        end
        assert_empty errors
        event, reporter_failed = output.lines.map { |line| JSON.parse(line) }
        assert_equal ["error", "worker_error", "run", "IOError"],
          event.values_at("level", "event", "phase", "exception_class")
        assert_equal({"level" => "error", "event" => "reporter_failed"}, reporter_failed)
        assert_equal [[failure, event.reject { |key, _| key == "level" }]], reports
        assert_same failure, reports.first[0]
        refute_includes output, "private"
      ensure
        keys.zip(previous) { |key, value| ENV[key] = value }
        Signal.trap("TERM", term)
        Signal.trap("INT", interrupt)
      end
    end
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
    require_relative "../framework/build/routes"
    FileUtils.mkdir_p(File.join(@directory, "build"))
    File.write(File.join(@directory, "application.rb"), <<~APP)
      Application = Facet::Application.new(database: ->(_build, _args) { nil },
        operations: ->(_services) { raise "HTTP must not start" })
    APP
    BuildRoutes.new(@directory).run
    command = [RbConfig.ruby, "-I", File.expand_path("../framework", __dir__), File.join(@directory, "build", "server.rb")]
    output, status = Open3.capture2e(*command, "migrate")
    assert status.success?, output
    [["worker"], ["jobs", "list"], ["jobs", "prune"]].each do |arguments|
      output, exit_status = Open3.capture2e(*command, *arguments)
      refute exit_status.success?
      assert_includes output, 'Job commands require an application jobs registry and require "facet/jobs"'
    end
  end

  def test_native_migration_rejects_postgresql_before_opening_connection
    require_relative "../framework/build/routes"
    FileUtils.mkdir_p(File.join(@directory, "build"))
    FileUtils.mkdir_p(File.join(@directory, "migrations"))
    File.write(File.join(@directory, "migrations", "001_init.sql"), "SELECT 1;")
    File.write(File.join(@directory, "application.rb"), <<~APP)
      Application = Facet::Application.new(database: ->(*) { raise "database opened" }, operations: ->(*) {})
    APP
    BuildRoutes.new(@directory).run
    command = [RbConfig.ruby, "-I", File.expand_path("../framework", __dir__), File.join(@directory, "build", "server.rb")]
    [{"FACET_DATABASE" => "postgresql://example/db"}, {"FACET_DATABASE" => nil}].each_with_index do |env, i|
      args = i.zero? ? ["ignored.sqlite"] : ["postgres://example/db"]
      output, status = Open3.capture2e(env, *command, "migrate", *args)
      refute status.success?
      assert_includes output, "PostgreSQL migrations require facet migrate from the source app"
      refute_includes output, "database opened"
    end
  end

  def test_job_hooks_without_the_jobs_runtime_fail_as_unconfigured
    require_relative "../framework/build/routes"
    FileUtils.mkdir_p(File.join(@directory, "build"))
    File.write(File.join(@directory, "application.rb"), <<~APP)
      Application = Facet::Application.new(jobs: {},
        database: ->(_build, _arguments) { raise "Database must not open" },
        operations: ->(_services) { raise "HTTP must not start" })
    APP
    BuildRoutes.new(@directory).run
    command = [RbConfig.ruby, "-I", File.expand_path("../framework", __dir__), File.join(@directory, "build", "server.rb")]
    output, exit_status = Open3.capture2e(*command, "jobs", "list")
    refute exit_status.success?
    assert_includes output, 'require "facet/jobs"'
  end

  def test_generated_sql_commands_report_missing_database_connection
    require_relative "../framework/build/routes"
    FileUtils.mkdir_p(File.join(@directory, "build"))
    FileUtils.mkdir_p(File.join(@directory, "migrations"))
    File.write(File.join(@directory, "migrations", "001_init.sql"), "SELECT 1;")
    File.write(File.join(@directory, "application.rb"), <<~APP)
      require "facet/jobs"
      Application = Facet::Application.new(jobs: {}, database: ->(_build, _args) { nil },
        operations: ->(_services) { raise "operations must not start" })
    APP
    BuildRoutes.new(@directory).run
    command = [RbConfig.ruby, "-I", File.expand_path("../framework", __dir__), File.join(@directory, "build", "server.rb")]
    { ["migrate"] => "SQLite migrations require a database connection",
      ["worker"] => "SQL jobs require a database connection",
      ["jobs", "list"] => "SQL jobs require a database connection",
      ["jobs", "prune"] => "SQL jobs require a database connection" }.each do |arguments, message|
      output, status = Open3.capture2e(*command, *arguments)
      refute status.success?
      assert_includes output, message
      refute_includes output, "operations must not start"
    end
  end

  def test_generated_admin_commands_open_only_the_database_for_valid_commands
    require_relative "../framework/build/routes"
    FileUtils.mkdir_p(File.join(@directory, "build"))
    File.write(File.join(@directory, "application.rb"), <<~APP)
      require "facet/jobs"
      require "sqlite3"

      Application = Facet::Application.new(
        reporting: -> { raise "private-reporting-startup" },
        jobs: {},
        database: ->(_build, arguments) {
          raise "Admin arguments reached the database hook incorrectly" unless arguments == [#{@database.filename.dump}]
          SQLite3::Database.new(arguments.first)
        },
        operations: ->(_services) { raise "An admin command must not initialize operations" }
      )
    APP
    BuildRoutes.new(@directory).run
    command = [RbConfig.ruby, "-I", File.expand_path("../framework", __dir__), File.join(@directory, "build", "server.rb"), "jobs"]

    {["list"] => [], ["list", "--failed"] => [], ["prune"] => {"pruned" => 0}}.each do |arguments, expected|
      output, status = Open3.capture2e(*command, *arguments, @database.filename)
      assert status.success?, output
      assert_equal expected, JSON.parse(output)
    end

    output, status = Open3.capture2e(*command, "unknown")
    refute status.success?
    assert_equal "Usage: server jobs list [--failed] or server jobs prune\n", output
  end

  private

  def with_reporting(reporter, level: :info)
    previous = Facet::Reporting.config
    Facet::Reporting.configure(Facet::Reporting::Config.new(level: level, reporter: reporter))
    yield
  ensure
    Facet::Reporting.configure(previous)
  end

  def async
    Thread.new do
      Thread.current.report_on_exception = false
      yield
    end
  end

  def wait_for
    Timeout.timeout(3) do
      sleep(0.005) until yield
    end
  end
end
