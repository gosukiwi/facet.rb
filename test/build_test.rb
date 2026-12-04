require "minitest/autorun"
require_relative "../framework/build"

class BuildTest < Minitest::Test
  def test_failed_recompile_preserves_the_server_and_database
    Dir.mktmpdir do |app|
      spinel = File.join(app, "spinel")
      File.write(spinel, <<~SCRIPT)
        #!#{RbConfig.ruby}
        if ARGV == ["--version"]
          puts #{RubyJSX::Build::VERSION.dump}
        else
          File.write(ARGV.last, "compiled")
          exit 1 if File.exist?(File.join(__dir__, "fail"))
        end
      SCRIPT
      File.chmod(0755, spinel)
      build = RubyJSX::Build.new(app, {"SPINEL_DIR" => app})
      build.run
      server = File.join(app, "build/server")
      assert_equal "compiled", File.read(server)
      File.write(server, "last good")
      database = File.join(app, "build/posts.sqlite3")
      File.write(database, "data")
      File.write(File.join(app, "fail"), "")
      assert_raises(RuntimeError) { build.run }
      assert_equal "last good", File.read(server)
      assert_equal "data", File.read(database)
    end
  end
end
