require "minitest/autorun"
require_relative "../framework/build"

class BuildTest < Minitest::Test
  def test_dev_reuses_linked_wasm_until_compiler_output_changes
    Dir.mktmpdir do |root|
      FileUtils.mkdir_p(File.join(root, "lib/wasm32-wasi"))
      File.write(File.join(root, "lib/wasm32-wasi/libspinel_rt_noexc.a"), "runtime")
      FileUtils.mkdir_p(File.join(root, "assets/client"))
      source = File.join(root, "badge.client.rb")
      File.write(source, "class Badge\nend")
      build = Facet::Build.new(root, {"SPINEL_DIR" => root, "WASI_SDK" => root})
      generated_c = "first"
      links = 0
      build.define_singleton_method(:command) do |program, *args|
        case File.basename(program)
        when "spinel"
          File.write(args.last, generated_c)
          File.write(File.join(File.dirname(args.last), "component.h"), "header")
        when "clang"
          links += 1
          File.write(args.last, generated_c)
        end
      end
      cache = File.join(root, "cache")
      wasm = File.join(root, "assets/client/badge.wasm")
      build.send(:compile_client, root, source, cache)
      File.unlink(wasm)
      build.send(:compile_client, root, source, cache)
      assert_equal 1, links
      assert_equal "first", File.read(wasm)
      generated_c = "second"
      build.send(:compile_client, root, source, cache)
      assert_equal 2, links
      assert_equal "second", File.read(wasm)
    end
  end

  def test_failed_recompile_preserves_the_server_and_database
    Dir.mktmpdir do |app|
      spinel = File.join(app, "spinel")
      File.write(spinel, <<~SCRIPT)
        #!#{RbConfig.ruby}
        if ARGV == ["--version"]
          puts #{Facet::Build::VERSION.dump}
        else
          File.write(ARGV.last, "compiled")
          exit 1 if File.exist?(File.join(__dir__, "fail"))
        end
      SCRIPT
      File.chmod(0755, spinel)
      build = Facet::Build.new(app, {"SPINEL_DIR" => app})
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
