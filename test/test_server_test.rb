require "minitest/autorun"
require "fileutils"
require "json"
require "rbconfig"
require "tmpdir"

require_relative "../framework/test_server"
require_relative "../framework/test_routes"

class TestServerTest < Minitest::Test
  def test_isolated_servers_reuse_build_and_clean_up_after_each_block
    Dir.mktmpdir("facet-test-server-") do |dir|
      app = File.join(dir, "app")
      workspace = File.join(dir, "workspace")
      FileUtils.mkdir_p([app, workspace])
      File.write(File.join(app, "settings.env"), "FACET_DATABASE=wrong\nFACET_PORT=9999\nOAUTH_CLIENT_ID=from-file\n")
      builds = 0
      builder = Object.new
      builder.define_singleton_method(:run) do |target|
        builds += 1
        FileUtils.mkdir_p(target)
        File.write(File.join(target, "server"), <<~RUBY)
          #!#{RbConfig.ruby}
          if ARGV[0] == "migrate"
            File.write(ENV.fetch("FACET_DATABASE"), ENV.fetch("OAUTH_CLIENT_ID", "default"))
            exit 0
          end
          $stdout.sync = true
          puts "Facet.rb at http://127.0.0.1:45678"
          trap("TERM") { exit 0 }
          sleep 10
        RUBY
        File.chmod(0o755, File.join(target, "server"))
      end
      original_new = Facet::Build.method(:new)
      Facet::Build.define_singleton_method(:new) { |*_args| builder }
      begin
        server = Facet::TestServer.new(app, workspace, env: Facet::Environment.new({"FACET_ENV_FILE" => "settings.env"}))
        paths = []
        server.run do |default_server|
          route_test = File.join(dir, "routes_test.rb")
          File.write(route_test, <<~RUBY)
            test "isolated DSL" do
              with_test_server(env: {"OAUTH_CLIENT_ID" => "dsl"}) do |server|
                assert_equal "dsl", File.read(server.database)
                assert_equal "http://127.0.0.1:45678", server.origin
              end
            end
          RUBY
          assert Facet::TestRoutes.new(default_server, server).run([route_test])
          server.with_test_server(env: {"OAUTH_CLIENT_ID" => nil}) do |isolated|
            assert_equal "default", File.read(isolated.database)
          end
          %w[first second].each do |value|
            server.with_test_server(env: {"OAUTH_CLIENT_ID" => value, "FACET_DATABASE" => "wrong"}) do |isolated|
              paths << isolated.database
              assert_equal value, File.read(isolated.database)
              assert_equal "http://127.0.0.1:45678", isolated.origin
              assert_instance_of Facet::BrowserSession, isolated.browser_session
            end
            refute File.exist?(paths.last)
          end
        end
        failed_path = nil
        assert_raises(RuntimeError) do
          server.with_test_server do |isolated|
            failed_path = isolated.database
            raise "scenario failed"
          end
        end
        refute File.exist?(failed_path)
        assert_equal 1, builds
        refute_equal paths[0], paths[1]
      ensure
        Facet::Build.define_singleton_method(:new, original_new)
      end
    end
  end

  def test_url_configuration_is_explicit_and_matches_migration_and_startup
    Dir.mktmpdir("facet-url-env-") do |dir|
      app = File.join(dir, "app")
      workspace = File.join(dir, "workspace")
      FileUtils.mkdir_p([app, File.join(workspace, "build")])
      File.write(File.join(app, "settings.env"), "FACET_BASE_PATH=/file\nFACET_ORIGIN=https://file.test\n")
      executable = File.join(workspace, "build/server")
      File.write(executable, <<~RUBY)
        #!#{RbConfig.ruby}
        require "json"
        keys = %w[FACET_BASE_PATH FACET_ORIGIN FACET_ENV FACET_DATABASE FACET_BIND FACET_PORT FACET_ENV_FILE]
        File.write(ENV.fetch("FACET_DATABASE") + (ARGV[0] == "migrate" ? ".migration" : ".startup"), JSON.generate(keys.to_h { |key| [key, ENV[key]] }))
        exit 0 if ARGV[0] == "migrate"
        $stdout.sync = true
        puts "Facet.rb at http://127.0.0.1:45678"
        trap("TERM") { exit 0 }
        sleep 10
      RUBY
      File.chmod(0o755, executable)
      builder = Object.new
      builder.define_singleton_method(:run) { |_target| }
      original_new = Facet::Build.method(:new)
      Facet::Build.define_singleton_method(:new) { |*_args| builder }
      begin
        env = Facet::Environment.new({"FACET_ENV_FILE" => "settings.env", "FACET_BASE_PATH" => "/parent",
                                      "FACET_ORIGIN" => "https://parent.test"})
        server = Facet::TestServer.new(app, workspace, env: env)
        check = lambda do |handle, base, origin|
          migration = JSON.parse(File.read(handle.database + ".migration"))
          startup = JSON.parse(File.read(handle.database + ".startup"))
          assert_equal migration, startup
          assert_equal({"FACET_BASE_PATH" => base, "FACET_ORIGIN" => origin, "FACET_ENV" => "test",
                        "FACET_DATABASE" => handle.database, "FACET_BIND" => nil, "FACET_PORT" => nil,
                        "FACET_ENV_FILE" => nil}, startup)
        end
        server.run do |default|
          check.call(default, "/", nil)
          [
            [Hash.new("https://default.test"), "/", nil],
            [{"FACET_BASE_PATH" => nil, "FACET_ORIGIN" => nil}, nil, nil],
            [{"FACET_BASE_PATH" => "/chanchito"}, "/chanchito", nil],
            [{"FACET_ORIGIN" => "https://budget.example.test"}, "/", "https://budget.example.test"],
            [{"FACET_BASE_PATH" => "/chanchito", "FACET_ORIGIN" => "https://budget.example.test",
              "FACET_ENV" => "production", "FACET_DATABASE" => "wrong", "FACET_BIND" => "wrong",
              "FACET_PORT" => "9999"}, "/chanchito", "https://budget.example.test"]
          ].each do |overrides, base, origin|
            server.with_test_server(env: overrides) { |handle| check.call(handle, base, origin) }
          end
        end
        file_env = Facet::Environment.new({"FACET_ENV_FILE" => "settings.env"})
        file_only = Facet::TestServer.new(app, workspace, env: file_env)
        file_only.with_test_server { |handle| check.call(handle, "/", nil) }
      ensure
        Facet::Build.define_singleton_method(:new, original_new)
      end
    end
  end

  def test_startup_exit_does_not_signal_a_reaped_process
    Dir.mktmpdir("facet-test-server-") do |dir|
      app = File.join(dir, "app")
      workspace = File.join(dir, "workspace")
      FileUtils.mkdir_p([app, File.join(workspace, "build")])
      executable = File.join(workspace, "build/server")
      File.write(executable, "#!#{RbConfig.ruby}\nexit(ARGV[0] == 'migrate' ? 0 : 1)\n")
      File.chmod(0o755, executable)
      builder = Object.new
      builder.define_singleton_method(:run) { |_target| }
      original_new = Facet::Build.method(:new)
      original_kill = Process.method(:kill)
      signals = []
      Facet::Build.define_singleton_method(:new) { |*_args| builder }
      Process.define_singleton_method(:kill) { |*args| signals << args }
      begin
        error = assert_raises(RuntimeError) { Facet::TestServer.new(app, workspace).run { flunk } }
        assert_includes error.message, "Test server exited during startup"
        assert_empty signals
      ensure
        Facet::Build.define_singleton_method(:new, original_new)
        Process.define_singleton_method(:kill, original_kill)
      end
    end
  end

  def test_run_invokes_migrate_without_database_positional_arg_and_sets_facet_database_env
    Dir.mktmpdir("facet-test-server-") do |dir|
      app = File.join(dir, "app")
      workspace = File.join(dir, "workspace")
      build_dir = File.join(workspace, "build")
      record_file = File.join(dir, "migrate_call.json")
      FileUtils.mkdir_p(app)
      FileUtils.mkdir_p(build_dir)

      executable = File.join(build_dir, "server")
      File.write(executable, <<~RUBY)
        #!#{RbConfig.ruby}
        require "json"
        if ARGV[0] == "migrate"
          File.write(#{record_file.inspect}, JSON.generate(argv: ARGV, database: ENV["FACET_DATABASE"]))
          exit 0
        end
        $stdout.sync = true
        puts "Facet.rb at http://127.0.0.1:45678"
        trap("TERM") { exit 0 }
        sleep 10
      RUBY
      File.chmod(0o755, executable)

      fake_builder = Object.new
      fake_builder.define_singleton_method(:run) { |_target| }
      original_new = Facet::Build.method(:new)
      Facet::Build.define_singleton_method(:new) { |_app, _env = nil| fake_builder }

      begin
        Facet::TestServer.new(app, workspace).run do |server|
          assert_equal "http://127.0.0.1:45678", server.origin
        end
      ensure
        Facet::Build.define_singleton_method(:new, original_new)
      end

      recorded = JSON.parse(File.read(record_file))
      assert_equal ["migrate"], recorded["argv"]
      assert_equal File.join(workspace, "app.sqlite3"), recorded["database"]
    end
  end
end
