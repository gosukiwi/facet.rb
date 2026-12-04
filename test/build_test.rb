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

  def test_failed_publication_restores_the_existing_browser_build
    Dir.mktmpdir do |root|
      FileUtils.cp_r(File.expand_path("../framework", __dir__), root)
      write(root, "node_modules/@bjorn3/browser_wasi_shim/dist/index.js", "shim")
      write(root, "node_modules/morphdom/dist/morphdom-esm.js", "morphdom")
      write(root, "app/client/counter.client.rb", "class Counter\nend\n")
      write(root, "app/app/page.rbx", "module Page\n  def self.render(operations, params)\n    <p>First</p>\n  end\nend\n")
      write(root, "toolchain/spinel", <<~SCRIPT)
        #!#{RbConfig.ruby}
        if ARGV == ["--version"]
          puts #{RubyJSX::Build::VERSION.dump}
        elsif ARGV.include?("--target=wasm32-wasi")
          File.write(ARGV.last, "/* SPINEL_LINK_OBJ: packages/sample.o */\n")
        else
          File.write(ARGV.last, "server " + ENV.fetch("REVISION"))
        end
      SCRIPT
      write(root, "toolchain/bin/clang", <<~SCRIPT)
        #!#{RbConfig.ruby}
        package = File.expand_path("packages/sample_wasi_noexc.o", ENV.fetch("SPINEL_DIR"))
        abort "missing WASI package" unless ARGV.include?(package)
        File.write(ARGV.last, "wasm " + ENV.fetch("REVISION"))
      SCRIPT
      File.chmod(0755, File.join(root, "toolchain/spinel"), File.join(root, "toolchain/bin/clang"))

      first_log, first_status = run_browser_build(root, "first")
      assert first_status.success?, first_log
      output = File.join(root, "app/build")
      assert_equal "server first", File.read(File.join(output, "server"))
      assert_equal "wasm first", File.read(File.join(output, "assets/client/counter.wasm"))
      assert_equal "shim", File.read(File.join(output, "assets/wasi/index.js"))
      write(root, "app/build/posts.sqlite3", "data")
      artifacts = Dir.glob("**/*", base: output).select { |path| File.file?(File.join(output, path)) }
      before = artifacts.to_h { |path| [path, File.binread(File.join(output, path))] }

      page = File.join(root, "app/app/page.rbx")
      File.write(page, File.read(page).sub("First", "Second"))
      failure_log, failure_status = run_browser_build(root, "second", fail_publish: true)
      refute failure_status.success?
      assert_includes failure_log, "late publication failure"
      assert_equal before, artifacts.to_h { |path| [path, File.binread(File.join(output, path))] }
    end
  end

  private

  def run_browser_build(root, revision, fail_publish: false)
    toolchain = File.join(root, "toolchain")
    env = {"SPINEL_DIR" => toolchain, "WASI_SDK" => toolchain, "REVISION" => revision}
    script = <<~'RUBY'
      root, fail_publish = ARGV
      require File.join(root, "framework/build")
      if fail_publish == "true"
        output = File.join(File.realpath(root), "app/build/server")
        File.singleton_class.prepend(Module.new do
          define_method(:rename) do |source, target|
            if target == output && File.read(source) == "server second"
              raise Errno::EACCES, "late publication failure"
            end
            super(source, target)
          end
        end)
      end
      RubyJSX::Build.new(File.join(root, "app")).run
    RUBY
    Open3.capture2e(env, RbConfig.ruby, "-e", script, root, fail_publish.to_s)
  end

  def write(root, relative, content)
    path = File.join(root, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
  end
end
