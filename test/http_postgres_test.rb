require "minitest/autorun"
require "net/http"
require "securerandom"
require "socket"
require "timeout"
require "uri"
require_relative "../framework/build"

class HTTPPostgresTest < Minitest::Test
  def test_a_blocked_database_query_does_not_block_another_handler
    url = ENV["FACET_TEST_PG_URL"]
    skip "Set FACET_TEST_PG_URL and SPINEL_DIR for the native PostgreSQL test" unless url && ENV["SPINEL_DIR"]

    require "pg"
    lock = SecureRandom.random_number(1 << 31)
    query = "SELECT pg_advisory_lock(#{lock})"
    Dir.mktmpdir("facet-http-postgres") do |app|
      write_app(app, query, lock)
      Facet::Build.new(app).run
      port = TCPServer.open("127.0.0.1", 0) { |server| server.addr[1] }
      origin = "http://127.0.0.1:#{port}"
      db = URI.parse(url)
      env = {
        "FACET_ENV" => "production", "FACET_BIND" => "127.0.0.1", "FACET_PORT" => port.to_s,
        "FACET_ORIGIN" => origin, "FACET_WORKERS" => "1", "FACET_HANDLERS_PER_WORKER" => "2",
        "SPINEL_WORKERS" => "1", "TEST_PG_HOST" => db.host, "TEST_PG_PORT" => db.port.to_s,
        "TEST_PG_DATABASE" => decode(db.path.delete_prefix("/")), "TEST_PG_USER" => decode(db.user),
        "TEST_PG_PASSWORD" => decode(db.password)
      }
      log = File.join(app, "server.log")
      pid = Process.spawn(env, File.join(app, "build/server"), chdir: app, out: log, err: [:child, :out], pgroup: true)
      fast = nil
      slow = nil
      begin
        Timeout.timeout(15) do
          sleep(0.01) until File.read(log).include?("Facet.rb at #{origin} (1 workers)") || Process.waitpid(pid, Process::WNOHANG)
          assert_includes File.read(log), "Facet.rb at #{origin} (1 workers)"
          fast = Net::HTTP.new("127.0.0.1", port, nil).start
          warm = fast.get("/")
          assert_equal ["200", "fast"], [warm.code, warm.body]
          assert_equal "keep-alive", warm["connection"]

          PG.connect(url) do |control|
            control.exec(query)
            begin
              slow = Thread.new { Net::HTTP.new("127.0.0.1", port, nil).get("/slow") }
              waiting = "SELECT 1 FROM pg_stat_activity WHERE wait_event_type = 'Lock' AND query = $1"
              sleep(0.01) until control.exec_params(waiting, [query]).ntuples > 0
              result = fast.get("/")
              assert_equal ["200", "fast"], [result.code, result.body]
              assert_predicate slow, :alive?
            ensure
              control.exec("SELECT pg_advisory_unlock(#{lock})")
            end
            result = slow.value
            assert_equal ["200", "slow"], [result.code, result.body]
          end
        end
      ensure
        fast&.finish if fast&.started?
        Process.kill("TERM", pid) rescue nil
        begin
          Timeout.timeout(5) { Process.waitpid(pid) }
        rescue Timeout::Error
          Process.kill("KILL", -pid) rescue nil
          Process.waitpid(pid) rescue nil
        rescue Errno::ECHILD
          nil
        end
        slow&.join(1)
      end
    end
  end

  private

  def decode(value)
    URI.decode_uri_component(value.to_s)
  end

  def write_app(app, query, lock)
    framework = File.expand_path("../framework", __dir__)
    File.write(File.join(app, "spin.toml"), <<~TOML)
      [package]
      name = "facet-postgres-test"
      [dependencies]
      facet = { path = #{framework.dump} }
      pg = "0.2.0"
    TOML
    File.write(File.join(app, "application.rb"), <<~RUBY)
      require "pg"
      module Application
        def self.operations(_build, _args)
          PG.connect(ENV.fetch("TEST_PG_HOST"), ENV.fetch("TEST_PG_PORT").to_i,
                     ENV.fetch("TEST_PG_DATABASE"), ENV.fetch("TEST_PG_USER"), ENV.fetch("TEST_PG_PASSWORD"))
        end
      end
    RUBY
    FileUtils.mkdir_p(File.join(app, "app/slow"))
    File.write(File.join(app, "app/route.rb"), <<~RUBY)
      module FastRoute
        def self.get(database, _params)
          database.exec("SELECT 1")
          Response.text("fast")
        end
      end
    RUBY
    File.write(File.join(app, "app/slow/route.rb"), <<~RUBY)
      module SlowRoute
        def self.get(database, _params)
          database.exec(#{query.dump})
          database.exec("SELECT pg_advisory_unlock(#{lock})")
          Response.text("slow")
        end
      end
    RUBY
  end
end
