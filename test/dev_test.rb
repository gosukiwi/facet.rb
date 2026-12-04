require "minitest/autorun"
require_relative "../framework/dev"

class DevTest < Minitest::Test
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
