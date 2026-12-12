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
        File.write(File.join(app, "migrations/009_cache.up.sql"), "unrelated application migration")
        commands = jobs_first ? [%w[schema install jobs], %w[schema install cache]] : [%w[schema install cache], %w[schema install jobs]]
        commands.each do |command|
          output, status = Open3.capture2e(File.join(ROOT, "bin/facet"), *command, chdir: app)
          assert status.success?, output
        end
        version = jobs_first ? "011" : "010"
        up = File.join(app, "migrations/#{version}_facet_cache.up.sql")
        down = File.join(app, "migrations/#{version}_facet_cache.down.sql")
        assert_equal File.read(File.join(ROOT, "framework/facet/cache/schema/sqlite.up.sql")), File.read(up)
        assert_equal File.read(File.join(ROOT, "framework/facet/cache/schema/sqlite.down.sql")), File.read(down)
        File.write(up, "user changes")
        output, status = Open3.capture2e(File.join(ROOT, "bin/facet"), "schema", "install", "cache", chdir: app)
        assert status.success?, output
        assert_equal "user changes", File.read(up)
        assert_equal "unrelated application migration", File.read(File.join(app, "migrations/009_cache.up.sql"))
        refute Dir.exist?(File.join(app, "migrations/postgresql"))
        assert_includes output, "Next: facet build, facet migrate"
        assert_equal 5, Dir.children(File.join(app, "migrations")).grep(/\.sql\z/).size
      end
    end
  end

  def test_infers_postgresql_schema_from_facet_database
    skip "Set SPINEL_DIR" unless ENV["SPINEL_DIR"]
    Dir.mktmpdir("facet cache pg ") do |app|
      File.write(File.join(app, "spin.toml"), "[package]\nname = \"cache-pg\"\n[dependencies]\nfacet = { path = #{File.join(ROOT, 'framework').dump} }\n")
      output, status = Open3.capture2e({ "FACET_DATABASE" => "postgres://localhost/cache" }, File.join(ROOT, "bin/facet"), "schema", "install", "cache", chdir: app)
      assert status.success?, output
      assert_equal File.read(File.join(ROOT, "framework/facet/cache/schema/postgresql.up.sql")), File.read(File.join(app, "migrations/001_facet_cache.up.sql"))
      assert_equal File.read(File.join(ROOT, "framework/facet/cache/schema/postgresql.down.sql")), File.read(File.join(app, "migrations/001_facet_cache.down.sql"))
      refute Dir.exist?(File.join(app, "migrations/postgresql"))
    end
  end

  def test_uses_resolved_runtime
    skip "Set SPINEL_DIR" unless ENV["SPINEL_DIR"]
    Dir.mktmpdir("facet cache runtime ") do |app|
      runtime = File.join(app, "runtime")
      FileUtils.cp_r(File.join(ROOT, "framework"), runtime)
      File.write(File.join(runtime, "facet/cache/schema/sqlite.up.sql"), "custom schema")
      File.write(File.join(app, "spin.toml"), "[package]\nname = \"cache-runtime\"\n[dependencies]\nfacet = { path = #{runtime.dump} }\n")
      output, status = Open3.capture2e(File.join(ROOT, "bin/facet"), "schema", "install", "cache", chdir: app)
      assert status.success?, output
      assert_equal "custom schema", File.read(File.join(app, "migrations/001_facet_cache.up.sql"))
    end
  end

  def test_sqlite_schema_rejects_null_keys_and_distinguishes_case
    database = SQLite3::Database.new(":memory:")
    database.execute_batch(File.read(File.join(ROOT, "framework/facet/cache/schema/sqlite.up.sql")))
    assert_raises(SQLite3::ConstraintException) do
      database.execute("INSERT INTO facet_cache_entries VALUES (NULL, 'value', 1)")
    end
    database.execute("INSERT INTO facet_cache_entries VALUES ('A', 'one', 1), ('a', 'two', 2)")
    assert_equal 2, database.get_first_value("SELECT count(*) FROM facet_cache_entries")
  ensure
    database&.close
  end

end
