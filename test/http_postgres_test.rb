require "minitest/autorun"
require "net/http"
require "open3"
require "securerandom"
require "timeout"
require "uri"
require_relative "../framework/build"

class HTTPPostgresTest < Minitest::Test
  def test_waiting_for_postgres_leaves_the_only_os_worker_free
    url = ENV["FACET_TEST_PG_URL"]
    skip "Set FACET_TEST_PG_URL and SPINEL_DIR for the native concurrency test" unless url && ENV["SPINEL_DIR"]

    require "pg"
    lock = SecureRandom.random_number(1 << 31)
    query = "SELECT pg_advisory_lock(#{lock})"
    Dir.mktmpdir("facet-http-postgres") do |app|
      write_app(app, query, lock)
      Facet::Build.new(app).run

      db = URI.parse(url)
      env = {"FACET_ENV" => "", "FACET_REQUEST_CONCURRENCY" => "4", "SPINEL_WORKERS" => "1",
             "TEST_PG_HOST" => db.host, "TEST_PG_PORT" => (db.port || 5432).to_s,
             "TEST_PG_DATABASE" => decode(db.path.delete_prefix("/")), "TEST_PG_USER" => decode(db.user),
             "TEST_PG_PASSWORD" => decode(db.password)}
      PG.connect(url) do |control|
        control.exec(query)
        Open3.popen2e(env, File.join(app, "build/server"), "0") do |stdin, output, server|
          stdin.close
          begin
            Timeout.timeout(10) do
              origin = output.each_line.find { |line| line.start_with?("Facet.rb at ") }
              assert origin, "Native server exited before listening"
              origin = origin.delete_prefix("Facet.rb at ").strip
              slow = Thread.new { Net::HTTP.get_response(URI(origin + "/slow")) }
              blocked = <<~SQL
                SELECT 1 FROM pg_stat_activity
                WHERE wait_event_type = 'Lock' AND query = $1
              SQL
              sleep(0.01) until control.exec_params(blocked, [query]).ntuples > 0

              fast = Net::HTTP.get_response(URI(origin + "/"))
              assert_equal ["200", "fast"], [fast.code, fast.body]
              assert_predicate slow, :alive?

              control.exec("SELECT pg_advisory_unlock(#{lock})")
              response = slow.value
              assert_equal ["200", "slow"], [response.code, response.body]
            end
          ensure
            Process.kill("TERM", server.pid) if server.alive?
          end
        end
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
    FileUtils.mkdir_p(File.join(app, "app", "slow"))
    File.write(File.join(app, "app", "route.rb"), <<~RUBY)
      module FastRoute
        def self.get(database, _params)
          database.exec("SELECT 1")
          Response.text("fast")
        end
      end
    RUBY
    File.write(File.join(app, "app", "slow", "route.rb"), <<~RUBY)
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
