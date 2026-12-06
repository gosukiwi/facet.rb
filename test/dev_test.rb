require "minitest/autorun"
require "timeout"
require "open3"
require "net/http"
require "socket"
require_relative "../framework/dev"

class DevTest < Minitest::Test
  def test_dangling_source_symlink_does_not_stall_snapshot
    Dir.mktmpdir do |app|
      File.symlink("missing.rb", File.join(app, "broken.rb"))
      dev = Facet::Dev.new(app, 3000)
      snapshot = Timeout.timeout(2) { dev.snapshot }
      refute_includes snapshot.keys, File.join(app, "broken.rb")
    end
  end

  def test_dev_cli_rejects_port_zero_with_clear_error
    Dir.mktmpdir do |app|
      _out, err, status = Open3.capture3(File.expand_path("../bin/facet", __dir__), "dev", "0", chdir: app)
      refute status.success?
      assert_includes err, "port must be between 1 and 65535"
    end
  end

  def test_snapshot_recovers_when_the_app_directory_disappears
    Dir.mktmpdir do |root|
      app = File.join(root, "app")
      moved = File.join(root, "moved")
      Dir.mkdir(app)
      source = File.join(File.realpath(app), "application.rb")
      File.write(source, "Application = Facet::Application.new(operations: ->(_) {})")
      dev = Facet::Dev.new(app, 3000)
      initial = dev.snapshot

      File.rename(app, moved)
      assert_equal initial.reject { |path, _mtime| path == source }, Timeout.timeout(1) { dev.snapshot }
      File.rename(moved, app)
      assert_equal initial, dev.snapshot
    end
  end

  def test_shutdown_succeeds_when_the_app_directory_disappears
    Dir.mktmpdir do |root|
      app = File.join(root, "app")
      Dir.mkdir(app)
      dev = Facet::Dev.new(app, 3000)
      dev.define_singleton_method(:snapshot) do
        File.rename(app, File.join(root, "moved"))
        shutdown
        super()
      end

      assert_nil Timeout.timeout(2) { dev.run }
    end
  end

  def test_watches_app_sources_and_ignores_build_output_and_data
    Dir.mktmpdir do |app|
      dev = Facet::Dev.new(app, 3000)
      initial = dev.snapshot
      FileUtils.mkdir_p(File.join(app, "build"))
      File.write(File.join(app, "build/server.rb"), "generated")
      File.write(File.join(app, "posts.sqlite3"), "data")
      assert_equal initial, dev.snapshot
      component = File.join(app, "count.client.rbx")
      File.write(component, "component")
      assert_includes dev.snapshot.keys, File.realpath(component)
      File.unlink(component)
      assert_equal initial, dev.snapshot
      FileUtils.mkdir_p(File.join(app, "config"))
      %w[spin.toml spin.lock browser.mjs config/javascript.json].each do |name|
        source = File.join(File.realpath(app), name)
        File.write(source, "")
        assert_includes dev.snapshot.keys, source
      end
    end
  end

  def test_ignores_generated_output_when_build_directory_is_a_symlink
    Dir.mktmpdir do |app|
      artifacts = File.join(app, "artifacts")
      Dir.mkdir(artifacts)
      File.symlink("artifacts", File.join(app, "build"))
      dev = Facet::Dev.new(app, 3000)
      before = dev.snapshot

      File.write(File.join(artifacts, "server.rb"), "generated")

      assert_equal before, dev.snapshot
    end
  end

  def test_detects_source_symlinks_retargeted_to_already_watched_sources
    Dir.mktmpdir do |app|
      %w[first second].each do |name|
        directory = File.join(app, name)
        Dir.mkdir(directory)
        source = File.join(directory, "label.rb")
        File.write(source, "module Label; TEXT = #{name.dump}; end")
        File.utime(0, 0, source)
      end
      directory_link = File.join(app, "components")
      source_link = File.join(app, "label.rb")
      File.symlink("first", directory_link)
      File.symlink("first/label.rb", source_link)
      dev = Facet::Dev.new(app, 3000)
      before = dev.snapshot

      File.unlink(directory_link)
      File.symlink("second", directory_link)
      after_directory_change = dev.snapshot
      refute_equal before, after_directory_change

      File.unlink(source_link)
      File.symlink("second/label.rb", source_link)
      refute_equal after_directory_change, dev.snapshot
    end
  end

  def test_watches_linked_directories_once_even_when_they_link_back
    Dir.mktmpdir do |root|
      app = File.join(root, "app")
      shared = File.join(root, "shared")
      FileUtils.mkdir_p([app, shared])
      File.symlink(shared, File.join(app, "components"))
      File.symlink(app, File.join(shared, "back"))
      watcher = Facet::Dev.new(app, 3000)
      before = watcher.snapshot
      File.write(File.join(shared, "label.rb"), "module Label; end")
      after = Timeout.timeout(2) { watcher.snapshot }
      assert_equal 1, (after.keys - before.keys).size
    end
  end

  def test_watches_imports_in_hidden_directories
    Dir.mktmpdir do |app|
      imported = File.join(app, ".components", "count.client.rbx")
      FileUtils.mkdir_p(File.dirname(imported))
      File.write(imported, "component")
      dev = Facet::Dev.new(app, 3000)

      assert_includes dev.snapshot.keys, File.realpath(imported)
    end
  end

  def test_rebuilds_global_css_for_an_app_without_browser_components
    Dir.mktmpdir do |app|
      File.write(File.join(app, "application.rb"), "Application = Facet::Application.new(operations: ->(_) {})")
      File.write(File.join(app, "spin.toml"), "[package]\nname = \"fixture\"\n")
      File.write(File.join(app, "startup.rb"), "")
      FileUtils.mkdir_p(File.join(app, "assets"))
      css = File.join(app, "assets/global.css")
      File.write(css, "body { color: red }")
      write_stub_compiler(app)
      port = available_port
      env = {"SPINEL_DIR" => app, "FIXTURE_STARTUP" => File.join(app, "startup.rb")}
      command = [File.expand_path("../bin/facet", __dir__), "dev", port.to_s]

      Open3.popen2e(env, *command, chdir: app) do |input, log, dev|
        input.close
        begin
          assert_match(/Rebuilt in/, next_build_result(log))
          assert_equal "body { color: red }", get(port, "/assets/global.css")
          File.write(css, "body { color: blue }")
          assert_match(/Rebuilt in/, next_build_result(log))
          assert_equal "body { color: blue }", get(port, "/assets/global.css")
        ensure
          Process.kill("TERM", dev.pid) if dev.alive?
        end
      end
    end
  end

  def test_dev_uses_selected_environment_file_for_mounted_readiness_and_reload
    Dir.mktmpdir do |app|
      File.write(File.join(app, "application.rb"), "Application = Facet::Application.new(operations: ->(_) {})")
      File.write(File.join(app, "spin.toml"), "[package]\nname = \"fixture\"\n")
      File.write(File.join(app, "startup.rb"), "")
      File.write(File.join(app, ".env"), "FACET_BASE_PATH=/my-app\nFACET_FIXTURE_VALUE=first\n")
      FileUtils.mkdir_p(File.join(app, "app"))
      File.write(File.join(app, "app/route.rb"), <<~'RUBY')
        module Index
          def self.get(_operations, _params)
            Response.text(ENV.fetch("FACET_FIXTURE_VALUE"))
          end
        end
      RUBY
      write_stub_compiler(app)
      port = available_port
      env = {"SPINEL_DIR" => app, "FIXTURE_STARTUP" => File.join(app, "startup.rb"),
             "FACET_ENV_FILE" => ".env", "FACET_BASE_PATH" => nil, "FACET_FIXTURE_VALUE" => nil}
      command = [File.expand_path("../bin/facet", __dir__), "dev", port.to_s]
      Open3.popen2e(env, *command, chdir: app) do |input, log, dev|
        input.close
        begin
          assert_match(/Rebuilt in/, next_build_result(log))
          refute_empty get(port, "/my-app/__facet/version")
          assert_equal "first", get(port, "/my-app")
          File.write(File.join(app, ".env"), "invalid line\n")
          File.write(File.join(app, "startup.rb"), "# invalid config rebuild\n")
          assert_match(/Invalid environment file .*Build failed/, next_build_result(log))
          assert dev.alive?, "watcher must survive invalid configuration"
          assert_equal "first", get(port, "/my-app")
          File.write(File.join(app, ".env"), "FACET_BASE_PATH=/new-app\nFACET_FIXTURE_VALUE=second\n")
          File.write(File.join(app, "startup.rb"), "# trigger rebuild\n")
          assert_match(/Rebuilt in/, next_build_result(log))
          refute_empty get(port, "/new-app/__facet/version")
          assert_equal "second", get(port, "/new-app")
        ensure
          begin
            Process.kill("TERM", dev.pid) if dev.alive?
          rescue Errno::ESRCH
            nil
          end
        end
      end
    end
  end

  def test_restores_the_previous_version_when_a_candidate_never_listens
    Dir.mktmpdir do |root|
      app = File.join(root, "app")
      FileUtils.mkdir_p(File.join(app, "app"))
      File.write(File.join(app, "application.rb"), <<~RUBY)
        Application = Facet::Application.new(database: ->(build, _args) { build }, operations: ->(services) {
          records = File.join(services.database, "records.txt")
          File.write(records, "empty") unless File.exist?(records)
          records
        })
      RUBY
      File.write(File.join(app, "app", "route.rb"), <<~RUBY)
        module Index
          def self.get(operations, _params)
            Response.text(File.read(operations))
          end
        end
      RUBY
      startup = File.join(app, "startup.rb")
      File.write(startup, "# start normally\n")
      File.write(File.join(app, "spin.toml"), "[package]\nname = \"fixture\"\n")
      write_stub_compiler(root)
      port = available_port
      env = {"SPINEL_DIR" => root, "FIXTURE_STARTUP" => startup}
      command = [File.expand_path("../bin/facet", __dir__), "dev", port.to_s]

      Open3.popen2e(env, *command, chdir: app) do |input, log, dev|
        input.close
        begin
          assert_match(/Rebuilt in/, next_build_result(log))
          original = get(port, "/__facet/version")
          assert_equal "empty", get(port, "/")
          File.write(File.join(app, "build", "records.txt"), "persisted")
          File.write(startup, "Signal.trap('TERM', 'IGNORE')\nsleep 60\n")
          assert_match(/Server startup failed/, next_build_result(log))
          assert_equal original, get(port, "/__facet/version")
          File.write(startup, "# start normally again\n")
          assert_match(/Rebuilt in/, next_build_result(log))
          refute_equal original, get(port, "/__facet/version")
          assert_equal "persisted", get(port, "/")
        ensure
          Process.kill("TERM", dev.pid) if dev.alive?
        end
      end
    end
  end

  private

  def available_port
    TCPServer.open("127.0.0.1", 0) { |socket| socket.addr[1] }
  rescue Errno::EACCES, Errno::EPERM => error
    skip error.message
  end

  def write_stub_compiler(root)
    FileUtils.mkdir_p(File.join(root, "bin"))
    spin = File.join(root, "bin", "spin")
    File.write(spin, "#!#{RbConfig.ruby}\nputs '--strict-require'\n")
    File.chmod(0755, spin)
    framework = File.expand_path("../framework", __dir__)
    spinel = File.join(root, "spinel")
    File.write(spinel, "#!#{RbConfig.ruby}\nframework = #{framework.dump}\n" + <<~'RUBY')
      if ARGV == ["--version"]
        puts "spinel 2026.11.29 (355f03cb)"
      else
        executable = ARGV.last
        startup = File.read(ENV.fetch("FIXTURE_STARTUP"))
        File.write(executable, "#!#{RbConfig.ruby}\n$LOAD_PATH.unshift(#{framework.dump})\n#{startup}\nload File.join(__dir__, 'server.rb')\n")
        File.chmod(0755, executable)
      end
    RUBY
    File.chmod(0755, spinel)
  end

  def next_build_result(log)
    Timeout.timeout(10) do
      log.each_line.find { |line| line.match?(/Rebuilt in|Build failed|Server startup failed/) }
    end
  end

  def get(port, path)
    response = Timeout.timeout(5) do
      loop do
        break Net::HTTP.new("127.0.0.1", port, nil).get(path)
      rescue Errno::ECONNREFUSED
        sleep 0.03
      end
    end
    assert_equal "200", response.code
    response.body
  end
end
