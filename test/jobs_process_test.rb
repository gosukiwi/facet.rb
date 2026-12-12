require "json"
require "minitest/autorun"
require "net/http"
require "securerandom"
require "socket"
require "timeout"
require "uri"
require_relative "../framework/build"

class JobsProcessTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)

  def test_worker_against_sqlite
    skip "Set SPINEL_DIR to test compiled SQLite jobs" unless ENV["SPINEL_DIR"]

    require "sqlite3"
    with_app("sqlite") do
      path = File.join(@app, "jobs.sqlite3")
      @env["FACET_DATABASE"] = path
      command("./build/server", "migrate")
      SQLite3::Database.new(path) do |db|
        db.busy_timeout = 1_000
        @query = ->(sql) { db.execute(sql) }
        verify_worker
      end
    end
  end

  def test_worker_against_postgresql
    url = ENV["FACET_TEST_PG_URL"]
    skip "Set FACET_TEST_PG_URL and SPINEL_DIR to test compiled PostgreSQL jobs" unless url && ENV["SPINEL_DIR"]

    require "pg"
    database = "facet_jobs_#{SecureRandom.hex(8)}"
    uri = URI.parse(url)
    uri.path = "/#{database}"
    test_url = uri.to_s
    PG.connect(url) do |administration|
      administration.exec("CREATE DATABASE #{database}")
      begin
        with_app("postgresql") do
          @env["FACET_DATABASE"] = test_url
          command(File.join(@app, "build", "server"), "migrate")
          PG.connect(test_url) do |db|
            assert_equal database, db.exec("SELECT current_database()").getvalue(0, 0)
            @query = ->(sql) { db.exec(sql).values }
            verify_worker
          end
        end
      ensure
        administration.exec("DROP DATABASE #{database}")
      end
    end
  end

  private

  def with_app(backend)
    @env = {
      "FACET_ENV" => nil, "FACET_WORKER" => nil, "SPINEL_WORKERS" => "1",
      "FACET_DATABASE" => (backend == "postgresql" ? "postgresql://placeholder" : nil),
      "FACET_JOBS_POLL_SECONDS" => "0.02", "FACET_JOBS_LEASE_SECONDS" => "0.6",
      "FACET_JOBS_RENEW_SECONDS" => "0.12", "FACET_TEST_REPORTING_LEVEL" => nil,
      "FACET_TEST_WORKER_FAILURE" => nil, "FACET_TEST_REPORTER_FAILURE" => nil
    }
    @children = {}
    Dir.mktmpdir("facet-jobs") do |directory|
      @app = directory
      fixture = File.join(__dir__, "fixtures/jobs")
      FileUtils.cp_r(%w[application.rb app].map { |name| File.join(fixture, name) }, @app)
      driver = backend == "sqlite" ? "sqlite" : "postgres"
      FileUtils.cp(File.join(fixture, "#{driver}_database.rb"), File.join(@app, "database.rb"))
      File.write(File.join(@app, "spin.toml"), <<~TOML)
        [package]
        name = "facet-jobs-test"
        [dependencies]
        facet = { path = #{File.join(ROOT, "framework").dump} }
      TOML
      migrations = File.join(@app, "migrations")
      FileUtils.mkdir_p(migrations)
      File.write(File.join(migrations, "001_test_tables.up.sql"), <<~SQL)
        CREATE TABLE requests (name TEXT PRIMARY KEY);
        CREATE TABLE deliveries (name TEXT, data TEXT);
      SQL
      File.write(File.join(migrations, "001_test_tables.down.sql"), <<~SQL)
        DROP TABLE IF EXISTS deliveries;
        DROP TABLE IF EXISTS requests;
      SQL
      command(File.join(ROOT, "bin/facet"), "schema", "install", "jobs")
      Facet::Build.new(@app).run
      yield
    ensure
      @children.each_key { |pid| stop(pid, "KILL") }
    end
  end

  def verify_worker
    launch("0") do |server, log|
      origin = wait_until { File.read(log)[%r{http://127[.]0[.]0[.]1:[0-9]+}] }
      TCPServer.open("127.0.0.1", 0) do |listener|
        assert_equal 0, enqueue(origin, "rolled-back", rollback: "yes")
        assert_empty @query.call("SELECT name FROM requests")
        assert_empty @query.call("SELECT id FROM facet_jobs")
        verify_renewal_and_shutdown(origin, listener)
        verify_restart(origin, listener)
      end
      stop(server)
    end
    verify_fatal_worker_reporting
    verify_history
    verify_attempt_reporting
    verify_expired_attempt_reporting
    verify_invalid_worker_reporting
  end

  def verify_renewal_and_shutdown(origin, listener)
    port = listener.addr[1]
    enqueue(origin, "ready-first", port: port)
    enqueue(origin, "ready-second", port: port)
    launch("worker") do |first, first_log|
      launch("worker") do |second, second_log|
        connect(listener) do |one|
          connect(listener) do |two|
            # Each worker must be inside a job before both are released to claim the target.
            assert_equal [first, second].sort, [worker_pid(one), worker_pid(two)].sort
            id = enqueue(origin, "held", port: port)
            assert_equal ["queued", "0"], job_row(id).first(2)
            one.write("y")
            two.write("y")
            verify_claim(origin, listener, id, {first => first_log, second => second_log})
          end
        end
      end
    end
    assert_equal [["held", '[true,{"count":42}]']], @query.call("SELECT name, data FROM deliveries WHERE name = 'held'")
  end

  def verify_claim(origin, listener, id, workers)
    connect(listener) do |job|
      owner = worker_pid(job)
      rival = (workers.keys - [owner]).fetch(0)
      original_deadline = job_row(id)[2].to_i
      wait_until do
        now = (Time.now.to_f * 1_000).to_i
        now >= original_deadline && job_row(id)[2].to_i > now
      end
      refute IO.select([listener], nil, nil, 0), "another worker started the held job"
      probe = enqueue(origin, "rival-probe", port: listener.addr[1])
      connect(listener) do |rival_job|
        assert_equal rival, worker_pid(rival_job)
        rival_job.write("y")
      end
      wait_until { job_row(probe)[0] == "succeeded" }
      refute IO.select([listener], nil, nil, 0), "another worker started the held job"
      signal(owner, "TERM")
      job.write("y")
      assert stop(owner, nil).success?, File.read(workers.fetch(owner))
      assert_equal ["succeeded", "1", "", ""], job_row(id)
      assert stop(rival).success?, File.read(workers.fetch(rival))
      workers.each_value { |log| assert_empty File.read(log) }
    end
  end

  def verify_restart(origin, listener)
    crashed = enqueue(origin, "crashed", port: listener.addr[1])
    launch("worker") do |worker, _log|
      connect(listener) do |job|
        assert_equal worker, worker_pid(job)
        assert stop(worker, "KILL").signaled?
      end
    end
    assert_equal ["running", "1"], job_row(crashed).first(2)
    delayed = enqueue(origin, "delayed", delay: 3)
    launch("worker") do |replacement, log|
      wait_until { job_row(crashed)[0] == "queued" }
      assert_equal ["queued", "1", "", "Job lease expired"], job_row(crashed)
      assert_equal ["queued", "0"], job_row(delayed).first(2)
      connect(listener, timeout: 16) do |job|
        assert_equal replacement, worker_pid(job)
        job.write("y")
      end
      wait_until { job_row(crashed)[0] == "succeeded" }
      assert_equal ["succeeded", "2"], job_row(crashed).first(2)
      assert_equal ["succeeded", "1"], job_row(delayed).first(2)
      assert stop(replacement).success?, File.read(log)
      entries = records(log)
      assert_equal 1, entries.size
      event = entries.first
      assert_equal ["warn", "job", crashed, "deliver", 1, "retry", nil, "lease_expired"],
        event.values_at("level", "event", "job_id", "job_name", "attempt", "outcome", "duration_ms", "failure_reason")
    end
  end

  def verify_history
    # A job left by a producer from an older release.
    @query.call("INSERT INTO facet_jobs (name, arguments_json, status, enqueued_at, available_at) VALUES ('removed', '{\"data\":\"private\"}', 'queued', 0, 0)")
    launch("worker", "FACET_TEST_REPORTER_FAILURE" => "1") do |worker, log|
      wait_until { @query.call("SELECT status FROM facet_jobs WHERE name = 'removed'") == [["failed"]] }
      assert stop(worker).success?, File.read(log)
      entries = records(log)
      assert_equal 3, entries.size
      event, reported, reporter_failed = entries
      assert_equal ["error", "job", "removed", 1, "failed", "unknown_handler"],
        event.values_at("level", "event", "job_name", "attempt", "outcome", "failure_reason")
      assert_equal event.reject { |key, _| key == "level" }, reported.fetch("context")
      assert_nil reported.fetch("exception_class")
      assert_equal({"event" => "reporter_failed", "level" => "error"}, reporter_failed)
      refute_includes File.read(log), "private"
    end
    list = JSON.parse(command("./build/server", "jobs", "list"))
    failed = JSON.parse(command("./build/server", "jobs", "list", "--failed"))
    assert_equal ["failed"] + ["succeeded"] * 6, list.map { |job| job.fetch("status") }
    assert_equal [["removed", "Job handler is not registered"]], failed.map { |job| job.values_at("name", "last_error") }
    refute list.any? { |job| job.key?("arguments_json") }
    assert_empty @query.call("SELECT id FROM facet_jobs WHERE arguments_json IS NOT NULL")
    finished_at = (Time.now.to_f * 1_000).to_i - 7_200_000
    @query.call("UPDATE facet_jobs SET finished_at = #{finished_at} WHERE status = 'succeeded'")
    assert_equal({"pruned" => 6}, JSON.parse(command("./build/server", "jobs", "prune")))
    assert_equal ["removed"], JSON.parse(command("./build/server", "jobs", "list")).map { |job| job.fetch("name") }
  end

  def verify_attempt_reporting
    TCPServer.open("127.0.0.1", 0) do |listener|
      port = listener.addr[1]
      @query.call(<<~SQL)
        INSERT INTO facet_jobs (name, arguments_json, status, attempt, enqueued_at, available_at)
        VALUES ('deliver', '{"key":"private-attempt","data":[],"port":#{port}}', 'queued', 3, 0, 0),
               ('deliver', '{"key":"debug-success","data":[],"port":0}', 'queued', 0, 0, 0)
      SQL
      id = @query.call("SELECT id FROM facet_jobs WHERE attempt = 3").first[0].to_i
      success_id = @query.call("SELECT id FROM facet_jobs WHERE attempt = 0").first[0].to_i
      launch("worker", "FACET_TEST_REPORTING_LEVEL" => "debug") do |worker, log|
        connect(listener) { |job| job.write("n") }
        wait_until { job_row(id).first(2) == ["queued", "4"] }
        wait_until { job_row(success_id)[0] == "succeeded" }
        @query.call("UPDATE facet_jobs SET available_at = 0 WHERE id = #{id}")
        connect(listener) { |job| job.write("n") }
        wait_until { job_row(id).first(2) == ["failed", "5"] }
        assert stop(worker).success?, File.read(log)
        entries = records(log)
        assert_equal 4, entries.size
        retry_event, success, terminal, reported = entries
        assert_equal ["warn", "job", id, 4, "retry", "NotImplementedError"],
          retry_event.values_at("level", "event", "job_id", "attempt", "outcome", "exception_class")
        assert_equal ["debug", "job", 1, "succeeded"], success.values_at("level", "event", "attempt", "outcome")
        assert_operator success.fetch("duration_ms"), :>=, 0
        assert_equal ["error", "job", id, 5, "failed", "NotImplementedError"],
          terminal.values_at("level", "event", "job_id", "attempt", "outcome", "exception_class")
        assert_equal terminal.reject { |key, _| key == "level" }, reported.fetch("context")
        assert_equal true, reported.fetch("original_error")
        refute_includes File.read(log), "private-attempt"
      end
    end
  end

  def verify_invalid_worker_reporting
    launch("worker", "FACET_TEST_WORKER_FAILURE" => "invalid-reporting") do |worker, log|
      assert_equal 1, stop(worker, nil).exitstatus
      assert_equal [
        {"event" => "worker_error", "level" => "error", "phase" => "startup", "exception_class" => "ArgumentError"}
      ], records(log)
    end
  end

  def verify_expired_attempt_reporting
    TCPServer.open("127.0.0.1", 0) do |listener|
      port = listener.addr[1]
      @query.call(<<~SQL)
        INSERT INTO facet_jobs (name, arguments_json, status, enqueued_at, available_at)
        VALUES ('deliver', '{"key":"recovery-ready-first","data":[],"port":#{port}}', 'queued', 0, 0),
               ('deliver', '{"key":"recovery-ready-second","data":[],"port":#{port}}', 'queued', 0, 0)
      SQL
      launch("worker") do |first, first_log|
        launch("worker") do |second, second_log|
          connect(listener) do |one|
            connect(listener) do |two|
              assert_equal [first, second].sort, [worker_pid(one), worker_pid(two)].sort
              @query.call(<<~SQL)
                INSERT INTO facet_jobs (name, arguments_json, status, attempt, enqueued_at, available_at, token, lease_expires_at)
                VALUES ('deliver', '{"key":"private-expiry"}', 'running', 5, 0, 0, 'expired-token', 1)
              SQL
              one.write("y")
              two.write("y")
            end
          end
          wait_until { @query.call("SELECT status FROM facet_jobs WHERE finished_at = 1") == [["failed"]] }
          assert stop(first).success?, File.read(first_log)
          assert stop(second).success?, File.read(second_log)
          entries = records(first_log) + records(second_log)
          assert_equal 2, entries.size
          event, reported = entries
          assert_equal ["error", "job", "deliver", 5, "failed", nil, "lease_expired"],
            event.values_at("level", "event", "job_name", "attempt", "outcome", "duration_ms", "failure_reason")
          assert_equal event.reject { |key, _| key == "level" }, reported.fetch("context")
          assert_nil reported.fetch("exception_class")
          refute_includes File.read(first_log) + File.read(second_log), "private-expiry"
        end
      end
    end
  end

  def verify_fatal_worker_reporting
    launch("worker", "FACET_TEST_WORKER_FAILURE" => "reporting") do |worker, log|
      assert_equal 1, stop(worker, nil).exitstatus
      refute_includes File.read(log), "private-reporting-startup"
      assert_equal [
        {"event" => "worker_error", "level" => "error", "phase" => "startup", "exception_class" => "RuntimeError"}
      ], records(log)
    end

    launch("worker", "FACET_TEST_WORKER_FAILURE" => "1") do |worker, log|
      refute stop(worker, nil).success?
      entries = records(log)
      assert_equal 2, entries.size
      event, reported = entries
      assert_equal ["error", "worker_error", "startup", "RuntimeError"],
        event.values_at("level", "event", "phase", "exception_class")
      assert_equal event.reject { |key, _| key == "level" }, reported.fetch("context")
      assert_equal true, reported.fetch("original_error")
      refute_includes File.read(log), "private-startup"
    end
  end

  def records(log)
    File.readlines(log).map { |line| JSON.parse(line) }
  end

  def enqueue(origin, key, **form)
    uri = URI(origin)
    request = Net::HTTP::Post.new("/", "Origin" => origin)
    request.set_form_data({"key" => key}.merge(form))
    response = Net::HTTP.new(uri.host, uri.port, nil).request(request)
    assert_equal form[:rollback] ? "422" : "201", response.code, response.body
    id = JSON.parse(response.body).fetch("id")
    assert_kind_of Integer, id
    id
  end

  def job_row(id)
    @query.call("SELECT status, attempt, lease_expires_at, last_error FROM facet_jobs WHERE id = #{id}").first.map(&:to_s)
  end

  def command(*args)
    output, status = Open3.capture2e(@env, *args, chdir: @app)
    assert status.success?, output
    output
  end

  def launch(argument, env = {})
    log = File.join(@app, "#{SecureRandom.hex(4)}.log")
    pid = Process.spawn(@env.merge(env), "./build/server", argument, chdir: @app, out: log, err: [:child, :out])
    @children[pid] = log
    yield pid, log
  rescue Timeout::Error => error
    flunk "#{argument} timed out at #{error.backtrace.find { |line| line.start_with?(__FILE__) }}. Process output: #{File.read(log)}"
  ensure
    stop(pid, "KILL") if @children.key?(pid)
  end

  def signal(pid, name)
    Process.kill(name, pid)
  rescue Errno::ESRCH
    nil
  end

  def stop(pid, name = "TERM")
    signal(pid, name) if name
    _, status = Timeout.timeout(5) { Process.waitpid2(pid) }
    @children.delete(pid)
    status
  end

  def connect(listener, timeout: 5)
    socket = Timeout.timeout(timeout) { listener.accept }
    yield socket
  ensure
    socket&.close
  end

  def worker_pid(socket)
    Timeout.timeout(5) { Integer(socket.gets) }
  end

  def wait_until
    Timeout.timeout(6) do
      loop do
        result = yield
        return result if result

        sleep(0.02)
      end
    end
  end
end
