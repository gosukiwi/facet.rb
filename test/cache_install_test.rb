require "minitest/autorun"
require "tmpdir"
require "fileutils"
require "open3"
require "sqlite3"

class CacheInstallTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)

  def test_installs_numbered_pair_preserves_edits_and_interoperates_with_jobs
    skip "Set SPINEL_DIR" unless ENV["SPINEL_DIR"]
    [true, false].each do |jobs_first|
      Dir.mktmpdir("facet cache ") do |app|
        File.write(File.join(app, "spin.toml"), "[package]\nname = \"cache-install\"\n[dependencies]\nfacet = { path = #{File.join(ROOT, 'framework').dump} }\n")
        FileUtils.mkdir_p(File.join(app, "migrations"))
        File.write(File.join(app, "migrations/009_cache.sql"), "unrelated application migration")
        commands = jobs_first ? [%w[jobs install], %w[cache install]] : [%w[cache install], %w[jobs install]]
        commands.each do |command|
          output, status = Open3.capture2e(File.join(ROOT, "bin/facet"), *command, chdir: app)
          assert status.success?, output
        end
        version = jobs_first ? "011" : "010"
        base = File.join(app, "migrations/#{version}_facet_cache.sql")
        override = File.join(app, "migrations/postgresql/#{version}_facet_cache.sql")
        assert_equal File.read(File.join(ROOT, "framework/facet/cache/schema/sqlite.sql")), File.read(base)
        assert_equal File.read(File.join(ROOT, "framework/facet/cache/schema/postgresql.sql")), File.read(override)
        File.write(base, "user changes")
        output, status = Open3.capture2e(File.join(ROOT, "bin/facet"), "cache", "install", chdir: app)
        assert status.success?, output
        assert_equal "user changes", File.read(base)
        assert_equal "unrelated application migration", File.read(File.join(app, "migrations/009_cache.sql"))
        refute File.exist?(File.join(app, "migrations/postgresql/009_cache.sql"))
        assert_includes output, "Next: facet build, facet migrate"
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
      refute File.exist?(File.join(app, "migrations/001_facet_cache.sql"))
      refute File.exist?(File.join(app, "migrations/postgresql/001_facet_cache.sql"))
      output, status = Open3.capture2e(File.join(ROOT, "bin/facet"), "cache", "install", chdir: app)
      assert status.success?, output
      assert_equal "custom schema", File.read(File.join(app, "migrations/001_facet_cache.sql"))
    end
  end

  def test_sqlite_schema_rejects_null_keys_and_distinguishes_case
    database = SQLite3::Database.new(":memory:")
    database.execute_batch(File.read(File.join(ROOT, "framework/facet/cache/schema/sqlite.sql")))
    assert_raises(SQLite3::ConstraintException) do
      database.execute("INSERT INTO facet_cache_entries VALUES (NULL, 'value', 1)")
    end
    database.execute("INSERT INTO facet_cache_entries VALUES ('A', 'one', 1), ('a', 'two', 2)")
    assert_equal 2, database.get_first_value("SELECT count(*) FROM facet_cache_entries")
  ensure
    database&.close
  end

end
