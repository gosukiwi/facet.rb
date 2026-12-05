require "minitest/autorun"
require "tmpdir"
require "fileutils"
require "open3"

class CacheInstallTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)

  def test_installs_numbered_pair_preserves_edits_and_interoperates_with_jobs
    skip "Set SPINEL_DIR" unless ENV["SPINEL_DIR"]
    [true, false].each do |jobs_first|
      Dir.mktmpdir("facet cache ") do |app|
        File.write(File.join(app, "spin.toml"), "[package]\nname = \"cache-install\"\n[dependencies]\nfacet = { path = #{File.join(ROOT, 'framework').dump} }\n")
        FileUtils.mkdir_p(File.join(app, "migrations"))
        File.write(File.join(app, "migrations/009_existing.sql"), "existing")
        commands = jobs_first ? [%w[jobs install], %w[cache install]] : [%w[cache install], %w[jobs install]]
        commands.each do |command|
          output, status = Open3.capture2e(File.join(ROOT, "bin/facet"), *command, chdir: app)
          assert status.success?, output
        end
        version = jobs_first ? "011" : "010"
        base = File.join(app, "migrations/#{version}_cache.sql")
        override = File.join(app, "migrations/postgresql/#{version}_cache.sql")
        assert_equal File.read(File.join(ROOT, "framework/facet/cache/schema/sqlite.sql")), File.read(base)
        assert_equal File.read(File.join(ROOT, "framework/facet/cache/schema/postgresql.sql")), File.read(override)
        File.write(base, "user changes")
        output, status = Open3.capture2e(File.join(ROOT, "bin/facet"), "cache", "install", chdir: app)
        assert status.success?, output
        assert_equal "user changes", File.read(base)
        assert_equal 3, Dir.children(File.join(app, "migrations")).grep(/\.sql\z/).size
      end
    end
  end

  def test_uses_resolved_runtime_and_rolls_back_a_failed_pair
    skip "Set SPINEL_DIR" unless ENV["SPINEL_DIR"]
    Dir.mktmpdir("facet cache runtime ") do |app|
      runtime = File.join(app, "runtime")
      FileUtils.cp_r(File.join(ROOT, "framework"), runtime)
      File.write(File.join(runtime, "facet/cache/schema/sqlite.sql"), "custom schema")
      File.write(File.join(app, "spin.toml"), "[package]\nname = \"cache-runtime\"\n[dependencies]\nfacet = { path = #{runtime.dump} }\n")
      script = <<~RUBY
        require #{File.join(ROOT, "framework/schema_install").dump}
        class << File
          alias original_link link
          def link(source, target)
            @links = (@links || 0) + 1
            raise "simulated publish failure" if @links == 2
            original_link(source, target)
          end
        end
        Facet::SchemaInstall.new(Dir.pwd, :cache).run
      RUBY
      output, status = Open3.capture2e(RbConfig.ruby, "-e", script, chdir: app)
      refute status.success?, output
      assert_includes output, "simulated publish failure"
      refute File.exist?(File.join(app, "migrations/001_cache.sql"))
      refute File.exist?(File.join(app, "migrations/postgresql/001_cache.sql"))
      output, status = Open3.capture2e(File.join(ROOT, "bin/facet"), "cache", "install", chdir: app)
      assert status.success?, output
      assert_equal "custom schema", File.read(File.join(app, "migrations/001_cache.sql"))
    end
  end

end
