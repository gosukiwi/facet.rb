require "minitest/autorun"
require "fileutils"
require "json"
require "rbconfig"
require "tmpdir"

require_relative "../framework/test_server"

class TestServerTest < Minitest::Test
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
        Facet::TestServer.new(app, workspace).run do |origin|
          assert_equal "http://127.0.0.1:45678", origin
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
