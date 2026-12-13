require "minitest/autorun"
require "digest"
require "json"
require "socket"
require "timeout"
require "uri"
require_relative "../framework/build"
require_relative "../framework/production"
require_relative "support/oauth_fixture"

class ProductionTest < Minitest::Test
  include OAuthFixture

  HOST = "127.0.0.1"

  def test_production_reads_injected_environment_without_global_env
    Dir.mktmpdir("facet-production-env") do |directory|
      bin_dir = File.join(directory, "bin")
      FileUtils.mkdir_p(bin_dir)
      executable = File.join(bin_dir, "facet-server")
      File.write(executable, "#!/bin/sh\n")
      File.chmod(0o755, executable)

      env = Facet::Environment.new({
        "PATH" => bin_dir,
        "FACET_ORIGIN" => "https://example.test:8443",
        "FACET_BIND" => "127.0.0.1",
        "FACET_PORT" => "4000",
        "FACET_WORKERS" => "2",
        "SPINEL_WORKERS" => "3"
      })
      assert_equal File.realpath(executable), HTTP::Production.executable_path("facet-server", env: env)

      production = HTTP::Production.new(executable, [], env: env)
      assert_equal "https://example.test:8443", production.instance_variable_get(:@origin)
      assert_equal "127.0.0.1", production.instance_variable_get(:@bind)
      assert_equal 4000, production.instance_variable_get(:@port)
      assert_equal 2, production.instance_variable_get(:@worker_count)
    end
  end

  def test_compiled_request_reporting_in_development_and_production
    skip "Set SPINEL_DIR for the compiled reporting test" unless ENV["SPINEL_DIR"]

    Dir.mktmpdir("facet-request-reporting") do |directory|
      app = File.join(directory, "source")
      FileUtils.mkdir_p(app)
      write_app(app)
      write_reporting_routes(app)
      Facet::Build.new(app).run
      build = File.join(app, "build")

      with_server(app, build, workers: "1", shutdown_timeout: "2") do |_pid, port|
        check_request_reporting(app, port, keep_alive_after_error: true)
        refute File.exist?(File.join(app, "supervisor-reporting")), "the supervisor ran the reporting hook"
      end

      log = File.join(app, "server.log")
      env = {"FACET_ENV" => "development", "FIXTURE_DIRECTORY" => app}
      pid = Process.spawn(env, File.join(build, "server"), "0", out: log, err: [:child, :out])
      begin
        Timeout.timeout(10) do
          port = nil
          wait_until { port = File.read(log)[/^Facet\.rb at http:\/\/127\.0\.0\.1:(\d+)$/, 1] }
          check_request_reporting(app, port.to_i, keep_alive_after_error: false)
        end
      ensure
        stop_server(pid)
      end
    end
  end

  def test_compiled_base_path_in_local_server_and_production_worker
    skip "Set SPINEL_DIR for the compiled mount test" unless ENV["SPINEL_DIR"]

    Dir.mktmpdir("facet-mount") do |app|
      write_app(app)
      FileUtils.mkdir_p(File.join(app, "app/items/[id]"))
      File.write(File.join(app, "app/items/[id]/route.rb"), <<~'RUBY')
        module ItemRoute
          ITEM_URL = Facet.path("/items/[id]", params: {id: 7})
          CSS_URL = Facet.asset_path("global.css")
          def self.get(request)
            Response.text(request.params.fetch("id") + ":" + request.params.fetch("query") + ":" + ITEM_URL + ":" + CSS_URL)
          end
          def self.post(request)
            Response.text(request.params.fetch("id") + ":" + request.form.fetch("payload"))
          end
        end
      RUBY
      File.write(File.join(app, "app/not-found.rbx"), <<~'RBX')
        module MissingView
          def self.render
            <p>App recovery</p>
          end
        end
      RBX
      FileUtils.mkdir_p(File.join(app, "assets"))
      File.write(File.join(app, "assets/global.css"), "body {}")
      Facet::Build.new(app).run
      build = File.join(app, "build")
      File.write(File.join(app, ".env"), "FACET_BASE_PATH=/my-app\n")
      check = lambda do |port|
        assert_equal [200, "ready"], response(request(port, "/my-app"))
        assert_equal [200, "ready"], response(request(port, "/my-app/"))
        assert_equal [200, "7:hello world:/my-app/items/7:/my-app/assets/global.css"], response(request(port, "/my-app/items/7?query=hello+world"))
        assert_equal [200, "body {}"], response(request(port, "/my-app/assets/global.css"))
        assert_equal [404, "<!doctype html>\n<p>App recovery</p>"], response(request(port, "/my-app/missing"))
        assert_equal [404, "Not found"], response(request(port, "/my-application"))
        [["/my-app/items/7", "http://#{HOST}:#{port}", 200, "7:hello world"],
         ["/items/7", "http://#{HOST}:#{port}", 404, "Not found"],
         ["/items/7", "http://wrong", 403, "Forbidden"]].each do |path, origin, code, expected|
          socket = TCPSocket.new(HOST, port)
          body = "payload=hello+world"
          socket.write("POST #{path} HTTP/1.1\r\nHost: #{HOST}:#{port}\r\nOrigin: #{origin}\r\nContent-Type: application/x-www-form-urlencoded\r\nContent-Length: #{body.bytesize}\r\nConnection: close\r\n\r\n#{body}")
          assert_equal [code, expected], response(socket)
          socket.close
        end
      end
      env = {"FACET_ENV_FILE" => ".env", "FACET_BASE_PATH" => nil}
      with_server(app, build, workers: "1", shutdown_timeout: "2", extra_env: env) { |_pid, port| check.call(port) }
      log = File.join(app, "server.log")
      pid = Process.spawn(env.merge("FACET_ENV" => "development", "FIXTURE_DIRECTORY" => app), File.join(build, "server"), "0", chdir: app, out: log, err: [:child, :out])
      begin
        Timeout.timeout(10) do
          port = nil
          wait_until { port = File.read(log)[/^Facet\.rb at http:\/\/127\.0\.0\.1:(\d+)$/, 1] }
          check.call(port.to_i)
        end
      ensure
        stop_server(pid)
      end
      output, status = Open3.capture2e({"FACET_BASE_PATH" => "/bad/", "FACET_ENV_FILE" => nil}, File.join(build, "server"), "0", chdir: app)
      refute status.success?
      assert_includes output, "FACET_BASE_PATH"
    end
  end

  def test_compiled_response_like_objects_serialize_and_reload
    skip "Set SPINEL_DIR for the compiled response test" unless ENV["SPINEL_DIR"]

    Dir.mktmpdir("facet-response-like") do |app|
      write_app(app)
      FileUtils.mkdir_p(File.join(app, "app", "custom"))
      File.write(File.join(app, "app", "custom", "route.rb"), <<~'RUBY')
        class CustomResponse
          attr_reader :code, :type, :body, :location, :set_cookie, :cache_control, :session_cookie
          def initialize
            @code = 200
            @type = "text/html"
            @body = "<p>Custom</p>"
            @location = ""
            @set_cookie = "theme=dark"
            @cache_control = "no-store"
            @session_cookie = ""
          end
        end
        module CustomRoute
          def self.get(request)
            response = CustomResponse.new
            request.params["reload"] == "1" ? HTTP.with_live_reload(response, "abc") : response
          end
        end
      RUBY
      Facet::Build.new(app).run
      with_server(app, File.join(app, "build"), workers: "1", shutdown_timeout: "2") do |_pid, port|
        ["/custom", "/custom?reload=1"].each do |path|
          client = request(port, path)
          status, body, headers = response_with_headers(client)
          assert_equal 200, status
          assert_includes body, "<p>Custom</p>"
          assert_includes body, "/__facet/version" if path.include?("reload")
          assert_equal "theme=dark", headers.fetch("set-cookie")
          assert_equal "no-store", headers.fetch("cache-control")
          refute headers.key?("vary")
          client.close
        end
      end
    end
  end

  def test_compiled_custom_error_view_in_both_server_modes
    skip "Set SPINEL_DIR for the compiled error view test" unless ENV["SPINEL_DIR"]

    Dir.mktmpdir("facet-error-view") do |app|
      write_app(app)
      write_reporting_routes(app)
      File.write(File.join(app, "app/error.rbx"), <<~'RBX')
        module ErrorView
          def self.render
            raise "private-view-error" if File.exist?(File.join(ENV.fetch("FIXTURE_DIRECTORY"), "break-error-view"))
            <html><body>Standalone recovery</body></html>
          end
        end
      RBX
      File.write(File.join(app, "app/layout.rbx"), <<~'RBX')
        module RootLayout
          def self.render(_content, _request)
            raise "private-layout-error"
          end
        end
      RBX
      FileUtils.mkdir_p(File.join(app, "app/page"))
      File.write(File.join(app, "app/page/page.rbx"), <<~'RBX')
        module FixturePage
          def self.render(_request)
            <p>Page</p>
          end
        end
      RBX
      Facet::Build.new(app).run
      build = File.join(app, "build")
      check = ->(port, connection) do
        ["/items/exception", "/page"].each do |path|
          client = request(port, path)
          status, body, headers = response_with_headers(client)
          assert_equal [500, "<!doctype html>\n<html><body>Standalone recovery</body></html>"], [status, body]
          assert_equal "text/html; charset=utf-8", headers.fetch("content-type")
          client.close
        end
        client = TCPSocket.new(HOST, port)
        client.write("GET /items/exception HTTP/1.1\r\nHost: #{HOST}:#{port}\r\nAccept: application/json\r\n\r\n")
        status, body, headers = response_with_headers(client)
        assert_equal [500, "Internal server error", connection], [status, body, headers.fetch("connection")]
        client.close
        File.write(File.join(app, "break-error-view"), "")
        client = request(port, "/items/exception")
        assert_equal [500, "Internal server error"], response(client)
        client.close
        File.unlink(File.join(app, "break-error-view"))
        log = File.read(File.join(app, "server.log"))
        reports = log.lines.filter_map { |line| JSON.parse(line) if line.start_with?("{") }.select { |record| record["event"] == "fixture_report" }
        assert_equal %w[ArgumentError RuntimeError ArgumentError ArgumentError], reports.last(4).map { |record| record.fetch("exception_class") }
        refute_includes log, "private-view-error"
      end
      with_server(app, build, workers: "1", shutdown_timeout: "2") { |_pid, port| check.call(port, "keep-alive") }
      log = File.join(app, "server.log")
      pid = Process.spawn({"FACET_ENV" => "development", "FIXTURE_DIRECTORY" => app}, File.join(build, "server"), "0", out: log, err: [:child, :out])
      begin
        Timeout.timeout(10) do
          port = nil
          wait_until { port = File.read(log)[/^Facet\.rb at http:\/\/127\.0\.0\.1:(\d+)$/, 1] }
          check.call(port.to_i, "close")
        end
      ensure
        stop_server(pid)
      end
    end
  end

  def test_compiled_reporter_can_wait_while_another_handler_responds
    skip "Set SPINEL_DIR for the compiled reporting test" unless ENV["SPINEL_DIR"]

    Dir.mktmpdir("facet-reporting-slots") do |app|
      write_app(app)
      write_reporting_routes(app)
      Facet::Build.new(app).run

      release = File.join(app, "release-reporter")
      env = {"FACET_HANDLERS_PER_WORKER" => "2", "SPINEL_WORKERS" => "1", "WAIT_IN_REPORTER" => "1"}
      with_server(app, File.join(app, "build"), workers: "1", shutdown_timeout: "2", extra_env: env) do |_pid, port|
        failing = request(port, "/items/exception")
        wait_until { File.exist?(File.join(app, "reporter-waiting")) }
        healthy = request(port, "/")
        assert IO.select([healthy], nil, nil, 2), "a blocked reporter stalled an unrelated request"
        assert_equal [200, "ready"], response(healthy)
        assert_nil IO.select([failing], nil, nil, 0)

        File.write(release, "")
        status, body, headers = response_with_headers(failing)
        assert_equal [500, "Internal server error"], [status, body]
        events = request_events(app).select { |event| event["request_id"] == headers.fetch("x-request-id") }
        assert_equal [500], events.map { |event| event.fetch("status") }
      ensure
        File.write(release, "")
        failing&.close
        healthy&.close
      end
    end
  end

  def test_workers_inherit_loaded_environment_without_reopening_file
    skip "Set SPINEL_DIR for the compiled production test" unless ENV["SPINEL_DIR"]

    Dir.mktmpdir("facet-production-env") do |app|
      write_app(app)
      File.write(File.join(app, "application.rb"), <<~RUBY)
        File.unlink(ENV.fetch("FACET_ENV_FILE")) if ENV["FACET_ENV_FILE"] && ENV["FACET_WORKER"] != "1"
        Application = Facet::Application.new(operations: ->(_services) { ENV.fetch("FACET_SAMPLE_VALUE") })
      RUBY
      File.write(File.join(app, "app/route.rb"), <<~RUBY)
        module IndexRoute
          def self.get(request); Response.text(request.operations); end
        end
      RUBY
      Facet::Build.new(app).run
      File.write(File.join(app, ".env"), "FACET_SAMPLE_VALUE=loaded\n")
      with_server(app, File.join(app, "build"), workers: "1", shutdown_timeout: "2",
                  extra_env: {"FACET_ENV_FILE" => ".env", "FACET_SAMPLE_VALUE" => nil}) do |_pid, port|
        assert_equal [200, "loaded"], response(request(port, "/"))
      end
    end
  end

  def test_compiled_release_serves_from_new_location_and_supervises_workers
    skip "Set SPINEL_DIR for the compiled production test" unless ENV["SPINEL_DIR"]

    Dir.mktmpdir("facet-production") do |directory|
      app = File.join(directory, "source")
      FileUtils.mkdir_p(app)
      write_app(app)
      Facet::Build.new(app).run

      build = File.join(directory, "release build")
      File.rename(File.join(app, "build"), build)
      environment = {"FACET_ENV" => "production", "FACET_WORKER" => "1"}
      output, status = Open3.capture2e(environment, File.join(build, "server"), "migrate", chdir: directory)
      assert status.success?, output

      asset = (0..255).to_a.pack("C*") * 1024
      FileUtils.mkdir_p(File.join(build, "assets/client"))
      File.binwrite(File.join(build, "assets/client/sample.wasm"), asset)

      with_server(directory, build, workers: nil, shutdown_timeout: "5") do |pid, port|
        check_default_request_reporting(directory, port)
        check_binary_response_headers(port)
        check_invalid_responses(port)
        check_pipelined_asset(port, asset)
        check_worker_ownership(port)
      end

      with_server(directory, build, workers: "2", shutdown_timeout: "2") do |_pid, port|
        check_handoff_past_full_worker(port)
      end

      File.unlink(File.join(directory, "release-holds"))
      with_server(directory, build, workers: "4", shutdown_timeout: "5", queue_limit: "5") do |_pid, port|
        check_worker_queue_quotas(directory, port)
      end

      Dir.glob(File.join(directory, "held-*")).each { |path| File.unlink(path) }
      File.unlink(File.join(directory, "release-holds"))
      with_server(directory, build, workers: "1", shutdown_timeout: "5") do |pid, port|
        check_connection_headroom(port)
        check_queue_and_graceful_shutdown(directory, pid, port)
      end

      Dir.glob(File.join(directory, "held-*")).each { |path| File.unlink(path) }
      File.unlink(File.join(directory, "release-holds"))
      with_server(directory, build, workers: "1", shutdown_timeout: "1") do |pid, port|
        check_shutdown_deadline(directory, pid, port)
      end
    end
  end

  def test_sqlite_lock_wait_does_not_block_a_second_handler
    skip "Set SPINEL_DIR for the compiled SQLite test" unless ENV["SPINEL_DIR"]

    require "sqlite3"
    Dir.mktmpdir("facet-production-sqlite") do |directory|
      app = File.join(directory, "source")
      FileUtils.mkdir_p(app)
      write_sqlite_app(app)
      Facet::Build.new(app).run

      build = File.join(directory, "release")
      File.rename(File.join(app, "build"), build)
      path = File.join(directory, "app.sqlite3")
      SQLite3::Database.new(path) do |lock|
        lock.execute("CREATE TABLE records (id INTEGER)")
        with_server(directory, build, workers: "1", shutdown_timeout: "5",
                    extra_env: {"FACET_HANDLERS_PER_WORKER" => "2", "SPINEL_WORKERS" => "1"}) do |_pid, port|
          lock.execute("BEGIN IMMEDIATE")
          writer = write_request(port)
          wait_until { File.exist?(File.join(directory, "writing")) }
          reader = request(port, "/health")
          assert IO.select([reader], nil, nil, 1), "the other handler should answer while SQLite waits"
          assert_equal [200, "healthy"], response(reader)
          assert_nil IO.select([writer], nil, nil, 0), "the write should still be blocked"
          lock.execute("COMMIT")
          assert_equal [200, "written"], response(writer)
          writer.close

          lock.execute("BEGIN IMMEDIATE")
          writer = write_request(port)
          assert IO.select([writer], nil, nil, 4), "SQLite should stop retrying when the timeout expires"
          assert_equal [500, "Internal server error"], response(writer)
          assert_equal 1, lock.get_first_value("SELECT COUNT(*) FROM records")
        ensure
          lock.execute("ROLLBACK") if lock.transaction_active?
          reader&.close
          writer&.close
        end
      end
    end
  end

  def test_compiled_oauth_callback_with_sqlite
    skip "Set SPINEL_DIR for the compiled OAuth test" unless ENV["SPINEL_DIR"]

    Dir.mktmpdir("facet-production-oauth") do |app|
      write_oauth_app(app)
      Facet::Build.new(app).run
      with_server(app, File.join(app, "build"), workers: "1", shutdown_timeout: "2") do |_pid, port|
        [nil, "provider-code"].each do |code|
          start = request(port, "/auth/google")
          status, _, headers = response_with_headers(start)
          assert_equal 303, status
          assert_equal "no-store", headers.fetch("cache-control")

          query = URI(headers.fetch("location")).query
          assert_includes query.split("&"), "provider_context=%FF"
          authorization = URI.decode_www_form(query).to_h
          cookie = headers.fetch("set-cookie").split(";").first
          fields = {"state" => authorization.fetch("state")}
          fields["code"] = code if code
          callback = request(port, "/tenant/auth/google/callback?#{URI.encode_www_form(fields)}", cookie: cookie)
          callback_status, body = response(callback)

          if code
            assert_equal 200, callback_status
            path_code, provider_code, verifier = JSON.parse(body)
            assert_equal ["tenant", code], [path_code, provider_code]
            challenge = [Digest::SHA256.digest(verifier)].pack("m0").tr("+/", "-_").delete_suffix("=")
            assert_equal authorization.fetch("code_challenge"), challenge
          else
            assert_equal [400, "invalid_callback"], [callback_status, body]
          end
        ensure
          start&.close
          callback&.close
        end
      end
    end
  end

  def test_empty_search_path_looks_in_the_current_directory
    original_path = ENV["PATH"]
    ENV["PATH"] = ""
    Dir.mktmpdir do |directory|
      executable = File.join(directory, "server")
      File.write(executable, "")
      File.chmod(0o700, executable)
      Dir.chdir(directory) do
        assert_equal File.realpath(executable), HTTP::Production.executable_path("server")
      end
    end
  ensure
    ENV["PATH"] = original_path
  end

  private

  def check_default_request_reporting(directory, port)
    client = request(port, "/?tag=private-default")
    status, body, headers = response_with_headers(client)
    assert_equal [200, "ready"], [status, body]
    record = request_events(directory).find { |event| event["request_id"] == headers.fetch("x-request-id") }
    refute_nil record
    assert_equal ["info", "/", 200], record.values_at("level", "route", "status")
    refute record.key?("query")
  ensure
    client&.close
  end

  def check_request_reporting(directory, port, keep_alive_after_error:)
    host = "#{HOST}:#{port}"
    request_ids = []
    TCPSocket.open(HOST, port) do |client|
      client.write("GET /items/private-path?tag=a+b&ignored=private-query&tag=c%2Bd HTTP/1.1\r\n" \
                   "Host: #{host}\r\nCookie: session=private-cookie\r\nX-Request-Id: inbound-id\r\n\r\n" \
                   "GET / HTTP/1.1\r\nHost: #{host}\r\n\r\n")
      status, body, headers = response_with_headers(client)
      assert_equal 200, status
      request_ids << headers.fetch("x-request-id")
      assert_match(/\A[0-9a-f]{32}\z/, request_ids.last)
      assert_equal request_ids.last, body
      status, body, headers = response_with_headers(client)
      assert_equal [200, "ready"], [status, body]
      request_ids << headers.fetch("x-request-id")
      client.write("GET /items/exception?tag=error-tag&ignored=private-exception-query HTTP/1.1\r\nHost: #{host}\r\n\r\n")
      status, body, headers = response_with_headers(client)
      assert_equal [500, "Internal server error"], [status, body]
      request_ids << headers.fetch("x-request-id")
      assert_equal(keep_alive_after_error ? "keep-alive" : "close", headers.fetch("connection"))
    end
    client = request(port, "/items/script-error")
    status, body, headers = response_with_headers(client)
    assert_equal [500, "Internal server error"], [status, body]
    request_ids << headers.fetch("x-request-id")
    client.close
    ["/items/intentional", "/unknown/private-target?tag=private-unmatched", "/assets/private-asset"].each do |path|
      client = request(port, path)
      _status, _body, headers = response_with_headers(client)
      request_ids << headers.fetch("x-request-id")
    ensure
      client&.close
    end
    TCPSocket.open(HOST, port) do |client|
      client.write("POST /items/private-path?tag=private-rejected HTTP/1.1\r\nHost: #{host}\r\n" \
                   "Origin: http://wrong.test\r\nContent-Type: application/x-www-form-urlencoded\r\n" \
                   "Content-Length: 12\r\n\r\nprivate-body")
      status, _body, headers = response_with_headers(client)
      assert_equal 403, status
      request_ids << headers.fetch("x-request-id")
    end
    assert_equal request_ids, request_ids.uniq

    log = File.read(File.join(directory, "server.log"))
    records = log.lines.filter_map { |line| JSON.parse(line) if line.start_with?("{") }
    events = records.select { |entry| entry["event"] == "request" }
    assert_equal request_ids, events.map { |entry| entry.fetch("request_id") }
    assert_equal ["/items/[id]", "/", "/items/[id]", "/items/[id]", "/items/[id]", "unmatched", "asset", "rejected"],
                 events.map { |entry| entry.fetch("route") }
    assert_equal [200, 200, 500, 500, 500, 404, 404, 403], events.map { |entry| entry.fetch("status") }
    assert_equal ["GET"] * 7 + ["POST"], events.map { |entry| entry.fetch("method") }
    assert_equal "info", events.first.fetch("level")
    assert_equal({"tag" => ["a b", "c+d"]}, events.first.fetch("query"))
    assert_equal({"tag" => "error-tag"}, events[2].fetch("query"))
    [events[1], *events.drop(3)].each { |entry| refute entry.key?("query") }
    events.each { |entry| assert_operator entry.fetch("duration_ms"), :>=, 0 }
    refute_match(/private-|inbound-id/, log)

    assert_equal 2, records.count { |entry| entry["event"] == "reporter_failed" }
    reports = records.select { |entry| entry["event"] == "fixture_report" }
    assert_equal 2, reports.length
    reports.zip(%w[ArgumentError NotImplementedError], request_ids[2, 2]) do |report, exception_class, request_id|
      assert_equal exception_class, report.fetch("exception_class")
      assert_equal [exception_class, "error"], events.find { |entry| entry["request_id"] == request_id }.values_at("exception_class", "level")
      assert_equal request_id, report.fetch("request_id")
      assert_equal "/items/[id]", report.fetch("route")
      assert_equal 500, report.fetch("status")
      refute report.key?("query")
    end
  ensure
    client&.close
  end

  def write_reporting_routes(app)
    application = File.join(app, "application.rb")
    reporting = <<~'RUBY'
        require "facet/reporting"
        REPORTING = -> {
            if ENV["FACET_ENV"] == "production" && ENV["FACET_WORKER"] != "1"
              File.write(File.join(ENV.fetch("FIXTURE_DIRECTORY"), "supervisor-reporting"), "")
            end
            reporter = ->(error, context) do
              if ENV["WAIT_IN_REPORTER"] == "1"
                directory = ENV.fetch("FIXTURE_DIRECTORY")
                File.write(File.join(directory, "reporter-waiting"), "")
                release = File.join(directory, "release-reporter")
                sleep(0.01) until File.exist?(release)
              end
              fields = context.merge("event" => "fixture_report", "exception_class" => error.class.name)
              puts JSON.generate(fields)
              raise "private-reporter-failure"
            end
            Facet::Reporting::Config.new(reporter: reporter, query: {"/items/[id]" => ["tag"]})
        }
      RUBY
    source = File.read(application).sub("operations: ->", "reporting: REPORTING, operations: ->")
    File.write(application, reporting + source)
    FileUtils.mkdir_p(File.join(app, "app/items/[id]"))
    File.write(File.join(app, "app/items/[id]/route.rb"), <<~'RUBY')
      module ItemRoute
        def self.get(request)
          case request.params.fetch("id")
          when "exception" then raise ArgumentError, "private-exception-message"
          when "script-error" then raise NotImplementedError, "private-script-error"
          when "intentional" then Response.text("intentional", 500)
          else Response.text(request.id.frozen? ? request.id : "mutable-id")
          end
        end
      end
    RUBY
  end

  def check_binary_response_headers(port)
    client = request(port, "/binary_headers")
    assert IO.select([client], nil, nil, 1), "response headers should be delivered"
    raw = client.read
    assert_includes raw, "Content-Type: text/plain; description=\"café\"\r\n".b
    assert_includes raw, "Cache-Control: test=\"\xFF\"\r\n".b

    follow_up = request(port, "/")
    assert IO.select([follow_up], nil, nil, 1), "worker should remain available"
    assert_equal [200, "ready"], response(follow_up)
  ensure
    client&.close
    follow_up&.close
  end

  def check_invalid_responses(port)
    client = nil
    %w[nil body status].each do |kind|
      client = request(port, "/invalid?kind=#{kind}")
      assert_equal [500, "Internal server error"], response(client)
      client.close

      client = request(port, "/")
      assert_equal [200, "ready"], response(client)
      client.close
    end
  ensure
    client&.close
  end

  def check_pipelined_asset(port, asset)
    host = "#{HOST}:#{port}"
    payload = "abcd" * 15_000
    form = "payload=#{payload}"
    TCPSocket.open(HOST, port) do |client|
      client.write("GET /assets/client/sample.wasm HTTP/1.1\r\nHost: #{host}\r\n\r\n" \
                   "POST / HTTP/1.1\r\nHost: #{host}\r\nOrigin: http://#{host}\r\nConnection: close\r\n" \
                   "Content-Type: application/x-www-form-urlencoded\r\nContent-Length: #{form.bytesize}\r\n\r\n#{form}")

      assert_equal [200, asset], response(client)
      assert_equal [200, payload], response(client)
      assert_nil client.read(1)
    end
  end

  def check_worker_ownership(port)
    pids = 4.times.map do
      client = request(port, "/pid")
      status, body = response(client)
      assert_equal 200, status
      client.close
      body
    end
    assert_equal 4, pids.uniq.length

    client = TCPSocket.new(HOST, port)
    host = "#{HOST}:#{port}"
    client.write("GET /pid HTTP/1.1\r\nHost: #{host}\r\n\r\n")
    first = response(client)
    client.write("GET /pid HTTP/1.1\r\nHost: #{host}\r\nConnection: close\r\n\r\n")
    assert_equal first, response(client), "a keep-alive connection must stay on its assigned worker"
    assert_equal pids.first, first.last, "connections should be assigned round-robin"
  ensure
    client&.close
  end

  def check_handoff_past_full_worker(port)
    pids = 2.times.map do
      client = request(port, "/pid")
      status, body = response(client)
      assert_equal 200, status
      pid = Integer(body, 10, exception: false)
      assert pid&.positive?, "expected a positive worker PID, got #{body.inspect}"
      pid
    ensure
      client&.close
    end
    assert_equal 2, pids.uniq.length, "expected two different workers"
    first, running = pids
    Process.kill("STOP", first)
    paused = first

    # The paused worker keeps its passed descriptors unread. Keep opening
    # connections until its control socket fills and confirm the other worker
    # continues receiving fresh connections throughout.
    512.times do
      TCPSocket.open(HOST, port) do
        client = request(port, "/pid")
        assert IO.select([client], nil, nil, 1), "a full worker channel blocked a healthy worker"
        assert_equal [200, running.to_s], response(client)
      ensure
        client&.close
      end
    end

    Process.kill("CONT", paused)
    paused = nil
    Timeout.timeout(3) do
      wait_until do
        client = request(port, "/pid")
        response(client) == [200, first.to_s]
      ensure
        client&.close
      end
    end
  ensure
    Process.kill("CONT", paused) if paused
  end

  def check_worker_queue_quotas(directory, port)
    held = 8.times.map { |i| request(port, "/hold?id=#{i}") }
    wait_until { held_pids(directory).length == 8 }

    # Five queued connections divide into quotas 2, 1, 1, 1. The sixth
    # targets the second worker, whose quota is already full.
    pending = 6.times.map { request(port, "/") }
    ready = IO.select(pending, nil, nil, 1)
    refute_nil ready
    assert_equal [pending.last], ready.first
    assert_equal 503, response(pending.last).first
    pending.first(5).each { |client| assert_equal 503, response(client).first }
  ensure
    File.write(File.join(directory, "release-holds"), "")
    held&.each(&:close)
    pending&.each(&:close)
  end

  def check_connection_headroom(port)
    clients = []
    128.times do
      client = TCPSocket.new(HOST, port)
      clients << client
      client.write("GET / HTTP/1.1\r\nHost: #{HOST}:#{port}\r\n\r\n")
      assert_equal [200, "ready"], response(client)
    end

    extra = request(port, "/")
    assert IO.select([extra], nil, nil, 1), "worker should accept another connection with 128 idle clients"
    assert_equal [200, "ready"], response(extra)
  ensure
    extra&.close
    clients&.each(&:close)
  end

  def check_queue_and_graceful_shutdown(directory, pid, port)
    held = 2.times.map { |i| request(port, "/hold?id=#{i}") }
    wait_until { held_pids(directory).length == 2 }

    # A canceled client must not free a handler while its work is still running.
    disconnected = held.pop
    disconnected.setsockopt(Socket::SOL_SOCKET, Socket::SO_LINGER, [1, 0].pack("ii"))
    disconnected.close

    check_queue(directory, port)

    waiting = request(port, "/")
    refute IO.select([waiting], nil, nil, 0.1)
    File.write(File.join(directory, "release-1"), "")
    assert_equal [200, "ready"], response(waiting)

    held << request(port, "/hold?id=2")
    wait_until { File.file?(File.join(directory, "held-2")) }
    queued = request(port, "/")
    overflow = request(port, "/")
    assert IO.select([overflow], nil, nil, 1), "overflow should confirm the queue is full"
    assert_equal 503, response(overflow).first

    Process.kill("TERM", pid)
    wait_until { !listening?(port) }
    assert IO.select([queued], nil, nil, 1), "shutdown should reject queued work"
    assert_equal 503, response(queued).first
    File.write(File.join(directory, "release-holds"), "")
    held.each { |client| assert_equal [200, "complete"], response(client) }
    assert Process.wait2(pid).last.success?
    assert_workers_stopped(directory)
  ensure
    waiting&.close
    queued&.close
    overflow&.close
    disconnected&.close unless disconnected&.closed?
    held&.each(&:close)
  end

  def check_queue(directory, port)
    started = monotonic
    pending = []
    2.times { pending << request(port, "/") }

    ready = IO.select(pending, nil, nil, 1)
    refute_nil ready, "the full queue should reject a request before the queue timeout"
    assert_equal 1, ready.first.length, "only the overflow request should be ready"
    rejected = ready.first.first
    status, _body, rejected_headers = response_with_headers(rejected)
    assert_equal 503, status

    waiting = (pending - [rejected]).first
    status, _body, waiting_headers = response_with_headers(waiting)
    assert_equal 503, status
    assert_operator monotonic - started, :>=, 1.75, "one request should wait for the two-second queue timeout"
    records = request_events(directory).to_h { |entry| [entry.fetch("request_id"), entry] }
    rejected_event = records.fetch(rejected_headers.fetch("x-request-id"))
    waiting_event = records.fetch(waiting_headers.fetch("x-request-id"))
    [rejected_event, waiting_event].each do |event|
      assert_equal ["rejected", 503], event.values_at("route", "status")
      refute event.key?("query")
    end
    assert_operator waiting_event.fetch("duration_ms"), :>=, 1750
  ensure
    pending&.each(&:close)
  end

  def check_shutdown_deadline(directory, pid, port)
    client = request(port, "/hold")
    wait_until { held_pids(directory).length == 1 }
    started = monotonic
    Process.kill("TERM", pid)
    Timeout.timeout(4) { Process.wait2(pid) }

    assert_operator monotonic - started, :>=, 0.8, "active requests should get a chance to finish"
    assert_workers_stopped(directory)
  ensure
    client&.close
  end

  def with_server(directory, build, workers:, shutdown_timeout:, queue_limit: "1", extra_env: {})
    port = TCPServer.open(HOST, 0) { |listener| listener.addr[1] }
    origin = "http://#{HOST}:#{port}"
    env = {
      "FACET_ENV" => "production", "FACET_BIND" => HOST, "FACET_PORT" => port.to_s,
      "FACET_ORIGIN" => origin, "FACET_WORKERS" => workers, "FACET_QUEUE_LIMIT" => queue_limit,
      "FACET_QUEUE_TIMEOUT" => "2", "FACET_SHUTDOWN_TIMEOUT" => shutdown_timeout,
      "FIXTURE_DIRECTORY" => directory, "PATH" => "#{build}:#{ENV.fetch("PATH", "")}"
    }.merge(extra_env)
    log = File.join(directory, "server.log")
    executable = File.join(File.basename(build), "server")
    pid = Process.spawn(env, [executable, "server"], chdir: directory, out: log, err: [:child, :out], pgroup: true)
    begin
      Timeout.timeout(15) do
        banner = "Facet.rb at #{origin} (#{workers || 4} workers)"
        wait_until { File.read(log).include?(banner) || Process.waitpid(pid, Process::WNOHANG) }
        assert_includes File.read(log), banner
        yield pid, port
      end
    rescue Timeout::Error
      flunk "Production server timed out: #{File.read(log)}"
    ensure
      File.write(File.join(directory, "release-holds"), "")
      stop_server(pid)
    end
  end

  def stop_server(pid)
    return if Process.waitpid(pid, Process::WNOHANG)

    Process.kill("TERM", pid)
    Timeout.timeout(5) { Process.waitpid(pid) }
  rescue Timeout::Error
    Process.kill("KILL", -pid)
    Process.waitpid(pid)
  rescue Errno::ESRCH, Errno::ECHILD
    nil
  ensure
    begin
      Process.kill("KILL", -pid)
    rescue Errno::ESRCH
      nil
    end
  end

  def request(port, path, cookie: nil)
    client = TCPSocket.new(HOST, port)
    cookie_header = "Cookie: #{cookie}\r\n" if cookie
    client.write("GET #{path} HTTP/1.1\r\nHost: #{HOST}:#{port}\r\n#{cookie_header}Connection: close\r\n\r\n")
    client
  rescue
    client&.close
    raise
  end

  def response(socket)
    response_with_headers(socket).first(2)
  end

  def response_with_headers(socket)
    status = socket.gets
    refute_nil status, "connection closed before a response"
    headers = {}
    while (line = socket.gets) && line != "\r\n"
      name, value = line.split(":", 2)
      headers[name.downcase] = value.strip
    end
    [status.split.fetch(1).to_i, socket.read(headers.fetch("content-length", "0").to_i).b, headers]
  end

  def request_events(directory)
    File.readlines(File.join(directory, "server.log")).filter_map do |line|
      event = JSON.parse(line) if line.start_with?("{")
      event if event && event["event"] == "request"
    end
  end

  def listening?(port)
    TCPSocket.open(HOST, port) {}
    true
  rescue Errno::ECONNREFUSED, Errno::ECONNRESET
    false
  end

  def held_pids(directory)
    Dir.glob(File.join(directory, "held-*")).map { |path| File.read(path).to_i }
  end

  def assert_workers_stopped(directory)
    held_pids(directory).each do |pid|
      assert_raises(Errno::ESRCH) { Process.kill(0, pid) }
    end
  end

  def wait_until
    sleep(0.01) until yield
  end

  def monotonic
    Process.clock_gettime(Process::CLOCK_MONOTONIC)
  end

  def write_request(port)
    client = TCPSocket.new(HOST, port)
    host = "#{HOST}:#{port}"
    client.write("POST /write HTTP/1.1\r\nHost: #{host}\r\nOrigin: http://#{host}\r\n" \
                 "Content-Type: application/x-www-form-urlencoded\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
    client
  rescue
    client&.close
    raise
  end

  def write_sqlite_app(app)
    framework = File.expand_path("../framework", __dir__)
    File.write(File.join(app, "spin.toml"), <<~TOML)
      [package]
      name = "facet-production-sqlite"
      [dependencies]
      facet = { path = #{framework.dump} }
    TOML
    File.write(File.join(app, "application.rb"), <<~'RUBY')
      require "facet/sqlite"

      Application = Facet::Application.new(operations: ->(_services) { Facet::SQLite.open(File.join(ENV.fetch("FIXTURE_DIRECTORY"), "app.sqlite3"), busy_timeout: 2_000) })
    RUBY
    FileUtils.mkdir_p(File.join(app, "app/health"))
    File.write(File.join(app, "app/health/route.rb"), <<~RUBY)
      module HealthRoute
        def self.get(_request)
          Response.text("healthy")
        end
      end
    RUBY
    FileUtils.mkdir_p(File.join(app, "app/write"))
    File.write(File.join(app, "app/write/route.rb"), <<~RUBY)
      module WriteRoute
        def self.post(request)
          File.write(File.join(ENV.fetch("FIXTURE_DIRECTORY"), "writing"), "")
          request.operations.execute("INSERT INTO records VALUES (1)")
          Response.text("written")
        end
      end
    RUBY
  end

  def write_app(app)
    framework = File.expand_path("../framework", __dir__)
    File.write(File.join(app, "spin.toml"), <<~TOML)
      [package]
      name = "facet-production-test"
      [dependencies]
      facet = { path = #{framework.dump} }
    TOML
    File.write(File.join(app, "application.rb"), <<~RUBY)
      Application = Facet::Application.new(operations: ->(_services) { ENV.fetch("FIXTURE_DIRECTORY") })
    RUBY
    FileUtils.mkdir_p(File.join(app, "app", "binary_headers"))
    File.write(File.join(app, "app", "binary_headers", "route.rb"), <<~'FIXTURE')
      module BinaryHeadersRoute
        def self.get(_request)
          Response.new(200, "text/plain; description=\"café\"", "ok", "", cache_control: "test=\"\xFF\"".b)
        end
      end
    FIXTURE
    FileUtils.mkdir_p(File.join(app, "app", "hold"))
    FileUtils.mkdir_p(File.join(app, "app", "invalid"))
    FileUtils.mkdir_p(File.join(app, "app", "pid"))
    File.write(File.join(app, "app", "pid", "route.rb"), <<~RUBY)
      module PidRoute
        def self.get(_request)
          Response.text(Process.pid.to_s)
        end
      end
    RUBY
    File.write(File.join(app, "app", "route.rb"), <<~RUBY)
      module IndexRoute
        def self.get(_request)
          Response.text("ready")
        end

        def self.post(request)
          Response.text(request.form.fetch("payload"))
        end
      end
    RUBY
    File.write(File.join(app, "app", "invalid", "route.rb"), <<~RUBY)
      module InvalidRoute
        def self.get(request)
          case request.params.fetch("kind")
          when "nil" then nil
          when "body" then Response.text(nil)
          when "status" then Response.text("bad", "200")
          end
        end
      end
    RUBY
    File.write(File.join(app, "app", "hold", "route.rb"), <<~'FIXTURE')
      module HoldRoute
        def self.get(request)
          pid = Process.pid
          id = request.params.fetch("id", "deadline")
          File.write(File.join(request.operations, "held-#{id}"), pid.to_s)
          release = File.join(request.operations, "release-holds")
          own_release = File.join(request.operations, "release-#{id}")
          sleep(0.01) until File.file?(release) || File.file?(own_release)
          Response.text("complete")
        end
      end
    FIXTURE
  end
end
