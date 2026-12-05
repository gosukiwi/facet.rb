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
    schema = "facet_jobs_#{SecureRandom.hex(8)}"
    PG.connect(url) do |db|
      db.exec("CREATE SCHEMA #{schema}")
      db.exec("SET search_path TO #{schema}")
      with_app("postgresql") do
        connection = db.conninfo_hash
        @env.merge!("FACET_DATABASE" => url, "PGOPTIONS" => "-c search_path=#{schema}",
                    "TEST_PG_SCHEMA" => schema, "TEST_PG_HOST" => connection.fetch(:host),
                    "TEST_PG_PORT" => connection.fetch(:port), "TEST_PG_DATABASE" => connection.fetch(:dbname),
                    "TEST_PG_USER" => connection.fetch(:user), "TEST_PG_PASSWORD" => connection.fetch(:password, ""))
        command(File.join(ROOT, "bin/facet"), "migrate")
        @query = ->(sql) { db.exec(sql).values }
        verify_worker
      end
    ensure
      db.exec("DROP SCHEMA #{schema} CASCADE")
    end
  end

  private

  def with_app(backend)
    @env = {
      "FACET_ENV" => nil, "FACET_WORKER" => nil, "SPINEL_WORKERS" => "1",
      "FACET_JOBS_POLL_SECONDS" => "0.02", "FACET_JOBS_LEASE_SECONDS" => "0.6",
      "FACET_JOBS_RENEW_SECONDS" => "0.12", "FACET_JOBS_SUCCESS_RETENTION_SECONDS" => nil,
      "FACET_JOBS_FAILURE_RETENTION_SECONDS" => nil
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
        #{'pg = "0.2.0"' if backend == "postgresql"}
      TOML
      migrations = File.join(@app, "migrations")
      FileUtils.mkdir_p(File.join(migrations, "postgresql"))
      File.write(File.join(migrations, "001_test_tables.sql"), <<~SQL)
        CREATE TABLE requests (name TEXT PRIMARY KEY);
        CREATE TABLE deliveries (name TEXT, data TEXT);
      SQL
      schemas = File.join(ROOT, "framework/facet/jobs/schema")
      FileUtils.cp(File.join(schemas, "sqlite.sql"), File.join(migrations, "002_jobs.sql"))
      FileUtils.cp(File.join(schemas, "postgresql.sql"), File.join(migrations, "postgresql/002_jobs.sql"))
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
        port = listener.addr[1]
        hold = enqueue(origin, "held", port: port)
        assert_equal 0, enqueue(origin, "rolled-back", rollback: "yes")
        assert_equal [["held"]], @query.call("SELECT name FROM requests")
        assert_equal [[hold.to_s, "queued", "0"]], @query.call("SELECT id, status, attempt FROM facet_jobs").map { |row| row.map(&:to_s) }
        verify_renewal_and_shutdown(listener, hold)
        verify_restart(origin, listener)
      end
      stop(server)
    end
    verify_history
  end

  def verify_renewal_and_shutdown(listener, id)
    launch("worker") do |first, log|
      connect(listener) do |job|
        deadline = job_row(id)[2].to_i
        launch("worker") do |second, rival_log|
          wait_until { job_row(id)[2].to_i > deadline + 600 }
          refute IO.select([listener], nil, nil, 0), "another worker started the held job"
          signal(first, "TERM")
          job.write("y")
          assert stop(first, nil).success?, File.read(log)
          assert_equal ["succeeded", "1", "", ""], job_row(id)
          assert stop(second).success?, File.read(rival_log)
        end
      end
      assert_empty File.read(log)
    end
    assert_equal [["held", '[true,{"count":42}]']], @query.call("SELECT name, data FROM deliveries")
  end

  def verify_restart(origin, listener)
    crashed = enqueue(origin, "crashed", port: listener.addr[1])
    launch("worker") do |worker, _log|
      connect(listener) { assert stop(worker, "KILL").signaled? }
    end
    assert_equal ["running", "1"], job_row(crashed).first(2)
    delayed = enqueue(origin, "delayed", delay: 3)
    launch("worker") do |replacement, log|
      wait_until { job_row(crashed)[0] == "queued" }
      assert_equal ["queued", "1", "", "Job lease expired"], job_row(crashed)
      assert_equal ["queued", "0"], job_row(delayed).first(2)
      connect(listener, timeout: 16) { |job| job.write("y") }
      wait_until { job_row(crashed)[0] == "succeeded" }
      assert_equal ["succeeded", "2"], job_row(crashed).first(2)
      assert_equal ["succeeded", "1"], job_row(delayed).first(2)
      assert stop(replacement).success?, File.read(log)
    end
  end

  def verify_history
    # A job left by a producer from an older release.
    @query.call("INSERT INTO facet_jobs (name, arguments_json, status, enqueued_at, available_at) VALUES ('removed', '{\"data\":\"private\"}', 'queued', 0, 0)")
    launch("worker") do |worker, log|
      wait_until { @query.call("SELECT status FROM facet_jobs WHERE name = 'removed'") == [["failed"]] }
      assert stop(worker).success?, File.read(log)
    end
    list = JSON.parse(command("./build/server", "jobs", "list"))
    failed = JSON.parse(command("./build/server", "jobs", "list", "--failed"))
    assert_equal %w[failed succeeded succeeded succeeded], list.map { |job| job.fetch("status") }
    assert_equal [["removed", "Job handler is not registered"]], failed.map { |job| job.values_at("name", "last_error") }
    refute list.any? { |job| job.key?("arguments_json") }
    assert_empty @query.call("SELECT id FROM facet_jobs WHERE arguments_json IS NOT NULL")
    @query.call("UPDATE facet_jobs SET finished_at = 0 WHERE status = 'succeeded'")
    assert_equal({"pruned" => 3}, JSON.parse(command("./build/server", "jobs", "prune")))
    assert_equal ["removed"], JSON.parse(command("./build/server", "jobs", "list")).map { |job| job.fetch("name") }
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

  def launch(argument)
    log = File.join(@app, "#{SecureRandom.hex(4)}.log")
    pid = Process.spawn(@env, "./build/server", argument, chdir: @app, out: log, err: [:child, :out])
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
