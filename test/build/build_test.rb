require "minitest/autorun"
require "cgi"
require_relative "../../framework/build"

class BuildTest < Minitest::Test
  def test_build_uses_the_external_apps_declared_packages
    skip "Set SPINEL_DIR to run the pinned build test" unless ENV["SPINEL_DIR"]

    Dir.mktmpdir do |root|
      app = File.join(root, "external app")
      write(app, "spin.toml", <<~TOML)
        [package]
        name = "external-app"

        [dependencies]
        facet = { path = "../facet runtime" }
        greetings = { path = "../greetings" }
      TOML
      runtime = File.join(root, "facet runtime")
      FileUtils.cp_r(File.expand_path("../../framework", __dir__), runtime)
      write(root, "facet runtime/facet.rb", <<~RUBY)
        require_relative "facet/application"
        require_relative "facet/base_path"
        require_relative "request"
        require_relative "http_request"
        require_relative "response"

        class Response
          def self.text(message, code = 200)
            Response.new(code, "text/plain", "Facet package: " + message)
          end
        end

        module HTTP
          class Production
            def self.executable_path(program)
              program
            end

            def initialize(_executable, _args)
            end

            def run
              raise "Production is outside this fixture"
            end
          end

          module ProductionWorker
            def self.run(_build, _operations)
              raise "Production is outside this fixture"
            end
          end

          def self.run(_build, _port, operations)
            puts Routes.dispatch("GET", "/", {}, operations).body
          end
        end
      RUBY
      write(root, "greetings/spin.toml", "[package]\nname = \"greetings\"\n")
      write(root, "greetings/greetings.rb", "GREETINGS = \"hello from an app dependency\"\n")
      write(app, "application.rb", <<~RUBY)
        require "greetings"

        Application = Facet::Application.new(operations: ->(_services) { GREETINGS })
      RUBY
      write(app, "app/route.rb", <<~RUBY)
        require "facet"

        module IndexRoute
          def self.get(request)
            Response.text(request.operations)
          end
        end
      RUBY

      Facet::Build.new(app).run

      executable = File.join(app, "build/server")
      environment = {"FACET_DATABASE" => nil, "FACET_ENV_FILE" => nil}
      output, status = Open3.capture2e(environment, [executable, executable])
      assert status.success?, output
      assert_equal "Facet package: hello from an app dependency\n", output
    end
  end

  def test_raw_client_files_are_not_discovered
    Dir.mktmpdir do |app|
      write_stub_spin(app, app)
      write(app, "client/counter.client.rb", "class Counter; end\n")
      write(app, "spinel", <<~SCRIPT)
        #!#{RbConfig.ruby}
        if ARGV == ["--version"]
          puts #{Facet::Build::VERSION.dump}
        else
          File.write(ARGV.last, "server")
        end
      SCRIPT
      File.chmod(0755, File.join(app, "spinel"))

      Facet::Build.new(app, {"SPINEL_DIR" => app}).run

      refute File.exist?(File.join(app, "build/assets/client/counter.wasm"))
    end
  end

  def test_dev_keeps_only_the_latest_successful_wasm_for_a_component
    Dir.mktmpdir do |root|
      FileUtils.mkdir_p(File.join(root, "lib/wasm32-wasi"))
      File.write(File.join(root, "lib/wasm32-wasi/libspinel_rt_noexc.a"), "runtime")
      FileUtils.mkdir_p(File.join(root, "assets/client"))
      name = "a" * 240
      source = File.join(root, "#{name}.browser.rb")
      File.write(source, "class Badge; end")
      component = Facet::BrowserComponent.new(name, source, "Badge")
      toolchain = Facet::BuildToolchain.new(root, {"SPINEL_DIR" => root, "WASI_SDK" => root})
      cache = File.join(root, "cache")
      build = Facet::BuildBrowser.new(toolchain, root, [], cache: cache)
      host = File.expand_path("../../framework/browser/host.c", __dir__)
      generated_c = "first"
      links = 0
      link_fails = false
      toolchain.define_singleton_method(:command) do |program, *args|
        case File.basename(program)
        when "spinel"
          File.write(args.last, generated_c)
          File.write(File.join(File.dirname(args.last), "component.h"), "header")
        when "clang"
          links += 1
          File.write(args.last, generated_c)
          raise "Link failed" if link_fails
        end
      end
      wasm = File.join(root, "assets/client/#{name}.wasm")
      build.compile_component(component, host)
      File.unlink(wasm)
      build.compile_component(component, host)
      assert_equal 1, links
      assert_equal "first", File.read(wasm)
      generated_c = "second"
      link_fails = true
      assert_raises(RuntimeError) { build.compile_component(component, host) }
      link_fails = false
      generated_c = "first"
      build.compile_component(component, host)
      assert_equal 2, links
      assert_equal "first", File.read(wasm)

      generated_c = "second"
      build.compile_component(component, host)
      assert_equal 3, links
      assert_equal "second", File.read(wasm)

      generated_c = "first"
      build.compile_component(component, host)
      assert_equal 4, links
      assert_equal "first", File.read(wasm)
    end
  end

  def test_dev_build_reuses_wasm_across_stages_and_relinks_for_an_import_edit
    skip "Set SPINEL_DIR and WASI_SDK to run the pinned build test" unless ENV["SPINEL_DIR"] && ENV["WASI_SDK"]

    Dir.mktmpdir do |app|
      framework = File.expand_path("../../framework", __dir__)
      write(app, "spin.toml", <<~TOML)
        [package]
        name = "browser-fixture"

        [dependencies]
        facet = { path = #{framework.dump} }
      TOML
      FileUtils.mkdir_p([File.join(app, "app"), File.join(app, "client")])
      File.write(File.join(app, "application.rb"), <<~RUBY)
        Application = Facet::Application.new(operations: ->(_services) { "fixture" })
      RUBY
      page = File.join(app, "app/page.rbx")
      File.write(page, <<~RBX)
        require_relative "../client/badge.client.rbx"
        module Page
          def self.render(_request)
            <p>First</p>
          end
        end
      RBX
      File.write(File.join(app, "client/badge.client.rbx"), <<~RBX)
        require_relative "label"

        class Badge
          def render
            <p>{Label.format("text")}</p>
          end
        end
      RBX
      label = File.join(app, "client/label.rb")
      File.write(label, <<~RUBY)
        module Label
          def self.format(text)
            "first " + text
          end
        end
      RUBY

      sdk = File.join(app, "wasi-sdk")
      clang = File.expand_path("bin/clang", ENV.fetch("WASI_SDK"))
      link_log = File.join(app, "wasm-links.log")
      FileUtils.touch(link_log)
      write(sdk, "bin/clang", <<~RUBY)
        #!#{RbConfig.ruby}
        output_option = ARGV.index("-o")
        output = ARGV[output_option + 1] if output_option
        if output && File.basename(output) == "badge.wasm" && !ARGV.include?("-c")
          File.open(#{link_log.dump}, "a") { |log| log.puts(output) }
        end
        exec(#{clang.dump}, *ARGV)
      RUBY
      File.chmod(0755, File.join(sdk, "bin/clang"))
      build = Facet::Build.new(app, ENV.to_h.merge("WASI_SDK" => sdk))
      workspace = File.join(app, "build/dev")
      cache = File.join(workspace, "cache")
      rebuild = ->(version) do
        output = File.join(workspace, version)
        build.run(output, dev_version: version, cache: cache)
        Digest::SHA256.file(File.join(output, "assets/client/badge.wasm")).hexdigest
      end

      initial = rebuild.call("initial")
      assert_equal 1, File.readlines(link_log).length
      File.write(page, File.read(page).sub("First", "Second"))
      assert_equal initial, rebuild.call("server-edit")
      assert_equal 1, File.readlines(link_log).length
      File.write(label, File.read(label).sub("first", "second"))
      refute_equal initial, rebuild.call("import-edit")
      assert_equal 2, File.readlines(link_log).length
    end
  end

  def test_native_compilation_requires_the_pinned_spinel_release_and_revision
    Dir.mktmpdir do |app|
      write_stub_spin(app, app)
      write(app, "spinel", <<~SCRIPT)
        #!#{RbConfig.ruby}
        if ARGV == ["--version"]
          puts File.read(File.join(__dir__, "version"))
        else
          File.write(ARGV.last, "compiled")
        end
      SCRIPT
      File.chmod(0755, File.join(app, "spinel"))

      build = Facet::Build.new(app, {"SPINEL_DIR" => app})
      output = File.join(app, "operation")
      compile = ->(version) do
        write(app, "version", version)
        build.compile_operation_test(File.join(app, "test.rb"), output)
      end

      %w[355f03cb 355f03cb3 355f03cb3c2b2fa2ce345dce8986419a0e8b815d].each do |hash|
        compile.call("spinel 2026.11.29 (#{hash}) [gcc 13.3.0 (cc)]")
        assert_equal "compiled", File.read(output)
      end
      [
        "spinel 2026.11.29 (355f03cb4)",
        "spinel 2026.11.29 (355f03c)",
        "spinel 2026.11.29 (355F03CB3)",
        "spinel 2026.11.28 (355f03cb3)"
      ].each do |version|
        error = assert_raises(RuntimeError) { compile.call(version) }
        assert_includes error.message, version
      end
    end
  end

  def test_failed_recompile_preserves_the_server_and_database
    Dir.mktmpdir do |app|
      write_stub_spin(app, app)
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

  def test_native_build_uses_session_cache_and_incremental_flags_in_dev
    Dir.mktmpdir do |app|
      write_stub_spin(app, app)
      spinel = File.join(app, "spinel")
      File.write(spinel, <<~SCRIPT)
        #!#{RbConfig.ruby}
        if ARGV == ["--version"]
          puts #{Facet::Build::VERSION.dump}
        else
          File.write(ARGV.last, [ENV["SPINEL_CACHE_DIR"], *ARGV].join("\\n"))
        end
      SCRIPT
      File.chmod(0755, spinel)
      build = Facet::Build.new(app, {"SPINEL_DIR" => app})
      cache = File.join(app, "session-cache")
      write(app, "assets/adapters/markdown_preview.js", "export function mount() {}")
      write(app, "assets/adapters/internal.txt", "fixture")
      development = File.join(app, "development")
      release = File.join(app, "release")

      build.run(development, dev_version: "dev", cache: cache)
      build.run(release)

      [development, release].each do |output|
        assert_equal "export function mount() {}", File.read(File.join(output, "assets/adapters/markdown_preview.js"))
        refute File.exist?(File.join(output, "assets/adapters/internal.txt"))
      end

      dev_cache, *dev_flags = File.readlines(File.join(development, "server"), chomp: true)
      release_cache, *release_flags = File.readlines(File.join(release, "server"), chomp: true)
      assert_equal File.join(cache, "native"), dev_cache
      assert_equal ENV.fetch("SPINEL_CACHE_DIR", ""), release_cache
      %w[--incremental --no-line-map -O0].each do |flag|
        assert_includes dev_flags, flag
        refute_includes release_flags, flag
      end
    end
  end

  def test_build_wires_development_flag_into_view_warning_compilation
    Dir.mktmpdir do |app|
      write_stub_spin(app, app)
      write(app, "spinel", <<~SCRIPT)
        #!#{RbConfig.ruby}
        if ARGV == ["--version"]
          puts #{Facet::Build::VERSION.dump}
        else
          File.write(ARGV.last, "server")
        end
      SCRIPT
      File.chmod(0755, File.join(app, "spinel"))
      write(app, "app/page.rbx", <<~RBX)
        module Page
          def self.render(_request = nil)
            <main><p key="dup">A</p><p key="dup">B</p><p key="ok">C</p></main>
          end
        end
      RBX
      build = Facet::Build.new(app, {"SPINEL_DIR" => app})
      development = File.join(app, "development")
      release = File.join(app, "release")

      build.run(development, dev_version: "dev")
      build.run(release)

      _out, dev_err = capture_io { load_view(development, "app/page.rb").render(nil) }
      assert_includes dev_err, "Facet warning:"
      assert_includes dev_err, "duplicate sibling keys"
      assert_includes dev_err, "dup"

      _out, release_err = capture_io { load_view(release, "app/page.rb").render(nil) }
      assert_empty release_err
    end
  end

  def test_build_views_passes_development_to_client_compilation
    Dir.mktmpdir do |app|
      app = File.realpath(app)
      build_directory = File.join(app, "build")
      FileUtils.mkdir_p(build_directory)
      write(app, "app/widget.client.rbx", <<~RBX)
        class Widget
          def render
            <div><p key="dup">A</p><p key="dup">B</p></div>
          end
        end
      RBX
      views = BuildViews.new(app, build_directory, development: true)
      output = views.compile(File.join(app, "app/widget.client.rbx"))

      assert_includes File.read(output), ", development: true)"
      assert_includes File.read("#{output}.browser.rb"), ", development: true)"

      namespace = Module.new
      namespace.module_eval(File.read(output), output, 1)
      _out, err = capture_io { namespace.const_get(:Widget).new.render }
      assert_includes err, "duplicate sibling keys"
      assert_includes err, "dup"
    end
  end

  def test_compiled_operation_uses_the_pinned_sqlite_engine
    skip "Set SPINEL_DIR and FACET_SQLITE_LIBDIR to run the pinned SQLite link test" unless ENV["SPINEL_DIR"] && ENV["FACET_SQLITE_LIBDIR"]

    Dir.mktmpdir do |app|
      write(app, "spin.toml", "[package]\nname = \"sqlite-link-fixture\"\n")
      write(app, "operation.rb", <<~RUBY)
        require "sqlite3"

        db = SQLite3::Database.new(":memory:")
        puts db.get_first_value("SELECT sqlite_version()")
        puts db.get_first_value("SELECT sqlite_source_id()")
        db.close
      RUBY
      libdir = File.join(app, "sqlite$engine")
      FileUtils.mkdir_p(libdir)
      archive = File.realpath(File.join(ENV.fetch("FACET_SQLITE_LIBDIR"), "libsqlite3.a"))
      File.symlink(archive, File.join(libdir, "libsqlite3.a"))
      executable = File.join(app, "operation")
      Facet::Build.new(app, ENV.to_h.merge("FACET_SQLITE_LIBDIR" => libdir))
                  .compile_operation_test(File.join(app, "operation.rb"), executable)

      output, status = Open3.capture2e(executable)
      assert status.success?, output
      assert_equal [
        "3.54.1",
        "2026-10-16 14:45:20 555e07ef33f69a0957d24d8e555b702464a131d6f1607f4c3c1e4551e8e6ca76"
      ], output.lines(chomp: true)
    end
  end

  def test_operation_build_links_only_the_configured_sqlite_archive_before_package_paths
    Dir.mktmpdir do |root|
      write_stub_spin(root, root, "--strict-require --link -L/vendor")
      write(root, "sqlite archive/libsqlite3.a", "")
      write(root, "sqlite archive/libsqlite3.so", "")
      write(root, "sqlite archive/libunrelated.a", "")
      write(root, "spinel", <<~SCRIPT)
        #!#{RbConfig.ruby}
        if ARGV == ["--version"]
          puts #{Facet::Build::VERSION.dump}
        else
          directory = ARGV.fetch(ARGV.index("--link") + 1).delete_prefix("-L")
          archive = File.realpath(File.join(__dir__, "sqlite archive/libsqlite3.a"))
          abort "unexpected archive directory" unless Dir.children(directory) == ["libsqlite3.a"]
          abort "wrong SQLite archive" unless File.realpath(File.join(directory, "libsqlite3.a")) == archive
          File.write(ARGV.last, ARGV.join("\\n"))
        end
      SCRIPT
      File.chmod(0755, File.join(root, "spinel"))

      libdir = File.join(root, "sqlite archive")
      build = Facet::Build.new(root, {"SPINEL_DIR" => root, "FACET_SQLITE_LIBDIR" => libdir})
      output = File.join(root, "operation")
      build.compile_operation_test(File.join(root, "test.rb"), output)

      links = File.readlines(output, chomp: true).each_cons(2).filter_map do |flag, value|
        value if flag == "--link"
      end
      sqlite, *other_links = links
      assert_match(%r{\A-L/tmp/facet-sqlite-}, sqlite)
      assert_equal ["-L/vendor"], other_links
      refute_path_exists sqlite.delete_prefix("-L")

      File.unlink(File.join(libdir, "libsqlite3.a"))
      error = assert_raises(RuntimeError) { build.compile_operation_test(File.join(root, "test.rb"), output) }
      assert_includes error.message, "libsqlite3.a"
    end
  end

  def test_publication_keeps_a_complete_browser_build_after_rename_failure_or_sigterm
    Dir.mktmpdir do |root|
      FileUtils.cp_r(File.expand_path("../../framework", __dir__), root)
      runtime = File.join(root, "declared runtime")
      FileUtils.cp_r(File.expand_path("../../framework", __dir__), runtime)
      write_stub_spin(File.join(root, "app"), File.join(root, "toolchain"), "--strict-require -I #{runtime} --link -L/vendor --link native.o")
      write(root, "libexec/sqlite/libsqlite3.a", "")
      write(runtime, "browser/vendor/wasi/index.js", "shim")
      write(runtime, "browser/vendor/morphdom.js", "morphdom")
      write(runtime, "browser/runtime.js", "// Declared runtime")
      write(root, "app/client/counter.client.rbx", "class Counter\n  def render\n    <p>Counter</p>\n  end\nend\n")
      write(root, "app/app/page.rbx", "require_relative \"../client/counter.client.rbx\"\nmodule Page\n  def self.render(_request)\n    <p>First</p>\n  end\nend\n")
      write(root, "toolchain/spinel", <<~SCRIPT)
        #!#{RbConfig.ruby}
        if ARGV == ["--version"]
          puts #{Facet::Build::VERSION.dump}
        elsif ARGV.include?("--target=wasm32-wasi")
          abort "native link flag leaked into browser build" if ARGV.include?("--link")
          File.write(ARGV.last, "/* SPINEL_LINK_OBJ: packages/sample.o */\n")
        else
          links = ARGV.each_cons(2).filter_map { |flag, value| value if flag == "--link" }
          sqlite, *other_links = links
          abort "unexpected native link flags" unless sqlite.start_with?("-L/tmp/facet-sqlite-") && other_links == ["-L/vendor", "native.o"]
          directory = sqlite.delete_prefix("-L")
          archive = #{File.join(File.realpath(root), "libexec/sqlite/libsqlite3.a").dump}
          abort "wrong SQLite archive" unless File.realpath(File.join(directory, "libsqlite3.a")) == archive
          File.write(ARGV.last, "server " + ENV.fetch("REVISION"))
        end
      SCRIPT
      write(root, "toolchain/bin/clang", <<~SCRIPT)
        #!#{RbConfig.ruby}
        package = File.expand_path("packages/sample_wasi_noexc.o", File.realpath(ENV.fetch("SPINEL_DIR")))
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
      assert_equal "// Declared runtime", File.read(File.join(output, "assets/facet.js"))
      assert_equal File.read(File.join(runtime, "browser/enhanced_form.mjs")), File.read(File.join(output, "assets/enhanced_form.mjs"))
      assert_equal File.read(File.join(runtime, "browser/js_interop.mjs")), File.read(File.join(output, "assets/js_interop.mjs"))
      assert_equal File.read(File.join(runtime, "browser/client_tree.mjs")), File.read(File.join(output, "assets/client_tree.mjs"))
      assert_equal File.read(File.join(runtime, "browser/dom_keys.mjs")), File.read(File.join(output, "assets/dom_keys.mjs"))
      assert_equal File.read(File.join(runtime, "browser/ownership.mjs")), File.read(File.join(output, "assets/ownership.mjs"))
      assert_equal File.read(File.join(runtime, "browser/portal.mjs")), File.read(File.join(output, "assets/portal.mjs"))
      assert_equal File.read(File.join(runtime, "browser/portal_runtime.mjs")), File.read(File.join(output, "assets/portal_runtime.mjs"))
      assert_equal File.read(File.join(runtime, "browser/portal_target.mjs")), File.read(File.join(output, "assets/portal_target.mjs"))
      assert_equal File.read(File.join(runtime, "browser/portal_content.mjs")), File.read(File.join(output, "assets/portal_content.mjs"))
      assert_equal File.read(File.join(runtime, "browser/range_patch.mjs")), File.read(File.join(output, "assets/range_patch.mjs"))
      write(root, "app/build/posts.sqlite3", "data")
      artifacts = Dir.glob("**/*", base: output).select { |path| File.file?(File.join(output, path)) }
      before = artifacts.to_h { |path| [path, File.binread(File.join(output, path))] }

      page = File.join(root, "app/app/page.rbx")
      File.write(page, File.read(page).sub("First", "Second"))
      failure_log, failure_status = run_browser_build(root, "second", publish_failure: :rename)
      refute failure_status.success?
      assert_includes failure_log, "late publication failure"
      assert_equal before, artifacts.to_h { |path| [path, File.binread(File.join(output, path))] }

      termination_log, termination_status = run_browser_build(root, "second", publish_failure: :term)
      assert_equal Signal.list.fetch("TERM"), termination_status.termsig, termination_log
      assert_equal "server second", File.read(File.join(output, "server"))
      assert_equal "wasm second", File.read(File.join(output, "assets/client/counter.wasm"))
      assert_equal "data", File.read(File.join(output, "posts.sqlite3"))
    end
  end

  def test_browser_mount_passes_props_and_scope_through_the_single_wasi_host_export
    skip "Set SPINEL_DIR and WASI_SDK to run the pinned browser scope test" unless ENV["SPINEL_DIR"] && ENV["WASI_SDK"]

    Dir.mktmpdir("facet-scope-browser") do |directory|
      app = File.realpath(directory)
      framework = File.expand_path("../../framework", __dir__)
      write(app, "spin.toml", <<~TOML)
        [package]
        name = "scope-browser-fixture"

        [dependencies]
        facet = { path = #{framework.dump} }
      TOML
      write(app, "client/scoped_field.client.rbx", <<~'RBX')
        class ScopedField
          def render
            <div id={uid(:field)}><label for={uid(:field)} aria-controls={uid(:field)} data-uid={uid(:field)}>Name</label></div>
          end
        end
      RBX
      stage = File.join(app, "build")
      FileUtils.mkdir_p(stage)
      views = BuildViews.new(app, stage)
      server_output = views.compile(File.join(app, "client/scoped_field.client.rbx"))
      components = views.browser_components
      assert_equal 1, components.length
      Facet::Build.new(app, ENV.to_h).build_browser(stage, components)
      header = File.read(File.join(stage, "generated/client/scoped_field/component.h"))
      assert_match(/sp_int sp_FacetClient_s_mount\(sp_String \* lv_text\);/, header)

      namespace = Module.new
      namespace.module_eval(File.read(server_output), server_output, 1)
      markup = namespace.const_get(:ScopedField).render.markup
      props = CGI.unescapeHTML(markup[/\bdata-ruby-props="([^"]+)"/, 1])
      scope = CGI.unescapeHTML(markup[/\bdata-ruby-scope="([^"]+)"/, 1])
      server_id = markup[/<div[^>]*\bid="([^"]+)"/, 1]
      server_label = markup[/<label[^>]*>/]
      refute_nil props
      refute_nil scope
      refute_equal "field", server_id
      assert_includes server_label, %(for="#{server_id}")
      assert_includes server_label, %(aria-controls="#{server_id}")

      wasm = File.join(stage, "assets/client/scoped_field.wasm")
      shim = File.join(stage, "assets/wasi/index.js")
      client_tree = File.join(stage, "assets/client_tree.mjs")
      script = File.join(app, "mount_scope.mjs")
      write(app, "mount_scope.mjs", <<~JS)
        import { readFileSync } from "node:fs";
        import { WASI, File, OpenFile, ConsoleStdout } from #{shim.dump};
        import { mountPayload } from #{client_tree.dump};

        const wasi = new WASI([], ["SPINEL_GC_SLAB=0"], [
          new OpenFile(new File([])),
          ConsoleStdout.lineBuffered((line) => console.error(line)),
          ConsoleStdout.lineBuffered((line) => console.error(line)),
        ], { debug: false });
        const { instance } = await WebAssembly.instantiate(readFileSync(#{wasm.dump}), {
          wasi_snapshot_preview1: wasi.wasiImport,
        });
        wasi.initialize(instance);
        const ruby = instance.exports;
        ruby.init();

        const encoder = new TextEncoder();
        const decoder = new TextDecoder();
        function readOutput(pointer) {
          return decoder.decode(new Uint8Array(ruby.memory.buffer, pointer, ruby.output_length()));
        }
        function render(props, scope) {
          const bytes = encoder.encode(mountPayload(props, scope));
          const buffer = ruby.allocate_mount_input(bytes.length);
          if (!buffer) throw new RangeError("Could not allocate component mount input.");
          try {
            new Uint8Array(ruby.memory.buffer, buffer, bytes.length).set(bytes);
            const handle = ruby.mount(buffer, bytes.length);
            try {
              return readOutput(ruby.value(handle));
            } finally {
              ruby.unmount(handle);
            }
          } finally {
            ruby.release_mount_input(buffer);
          }
        }

        const [props, scope, otherScope] = JSON.parse(process.argv[2]);
        console.log(JSON.stringify({ markup: render(props, scope), other: render(props, otherScope) }));
      JS

      stdout, stderr, status = Open3.capture3("node", script, JSON.generate([props, scope, "_other_scope"]))
      assert status.success?, [stdout, stderr].join
      result = JSON.parse(stdout)
      browser = result.fetch("markup")
      browser_label = browser[/<label[^>]*>/]
      assert_equal server_id, browser[/<div[^>]*\bid="([^"]+)"/, 1]
      assert_includes browser_label, %(for="#{server_id}")
      assert_includes browser_label, %(aria-controls="#{server_id}")
      assert_equal server_label[/\bdata-uid="([^"]+)"/, 1], browser_label[/\bdata-uid="([^"]+)"/, 1]

      other = result.fetch("other")
      other_id = other[/<div[^>]*\bid="([^"]+)"/, 1]
      refute_equal server_id, other_id
      refute_equal "field", other_id
      assert_includes other, %(for="#{other_id}")
      assert_includes other, %(aria-controls="#{other_id}")
    end
  end

  private

  def load_view(output, relative)
    namespace = Module.new
    namespace.module_eval(File.read(File.join(output, "views", relative)), relative, 1)
    namespace.const_get(File.basename(relative, ".rb").split("_").map(&:capitalize).join)
  end

  def write_stub_spin(app, toolchain, flags = "--strict-require")
    write(app, "spin.toml", "[package]\nname = \"fixture\"\n")
    write(toolchain, "bin/spin", "#!#{RbConfig.ruby}\nputs #{flags.dump}\n")
    File.chmod(0755, File.join(toolchain, "bin/spin"))
  end

  def run_browser_build(root, revision, publish_failure: nil)
    toolchain = File.join(root, "toolchain")
    env = {"SPINEL_DIR" => toolchain, "WASI_SDK" => toolchain, "REVISION" => revision, "FACET_SQLITE_LIBDIR" => nil}
    script = <<~'RUBY'
      root, publish_failure = ARGV
      require File.join(root, "framework/build")
      unless publish_failure.empty?
        output = File.join(File.realpath(root), "app/build/server")
        File.singleton_class.prepend(Module.new do
          define_method(:rename) do |source, target|
            if target == output && File.read(source) == "server second"
              case publish_failure
              when "rename"
                raise Errno::EACCES, "late publication failure"
              when "term"
                Process.kill("TERM", Process.pid)
              end
            end
            super(source, target)
          end
        end)
      end
      Facet::Build.new(File.join(root, "app")).run
    RUBY
    Open3.capture2e(env, RbConfig.ruby, "-e", script, root, publish_failure.to_s)
  end

  def write(root, relative, content)
    path = File.join(root, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
  end
end
