require "minitest/autorun"
require "timeout"
require "open3"
require_relative "../framework/dev"

class DevTest < Minitest::Test
  def test_dangling_source_symlink_does_not_stall_snapshot
    Dir.mktmpdir do |app|
      File.symlink("missing.rb", File.join(app, "broken.rb"))
      dev = RubyJSX::Dev.new(app, 3000, [])
      snapshot = Timeout.timeout(2) { dev.snapshot }
      refute_includes snapshot.keys, File.join(app, "broken.rb")
    end
  end

  def test_dev_cli_rejects_port_zero_with_clear_error
    Dir.mktmpdir do |app|
      _out, err, status = Open3.capture3(RbConfig.ruby, File.expand_path("../bin/dev", __dir__), app, "0")
      refute status.success?
      assert_includes err, "port must be between 1 and 65535"
    end
  end

  def test_watches_app_sources_and_ignores_build_output_and_data
    Dir.mktmpdir do |app|
      dev = RubyJSX::Dev.new(app, 3000, [])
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
    end
  end
end
