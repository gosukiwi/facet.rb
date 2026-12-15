require "minitest/autorun"
require "tmpdir"
require "fileutils"
require "open3"

class SchemaInstallTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)

  def test_installs_session_and_rate_limit_migration_pairs
    skip "Set SPINEL_DIR" unless ENV["SPINEL_DIR"]
    databases = {"sqlite" => "app.sqlite3", "postgresql" => "postgresql://facet@127.0.0.1/test"}
    databases.each do |dialect, database|
      Dir.mktmpdir do |app|
        File.write(File.join(app, "spin.toml"), "[package]\nname = \"schema-install\"\n[dependencies]\nfacet = { path = #{File.join(ROOT, 'framework').dump} }\n")
        env = {"FACET_DATABASE" => database, "FACET_ENV_FILE" => nil}
        [["sessions", "session", "001_sessions"], ["rate-limits", "rate_limit", "002_rate_limits"]].each do |name, template, migration|
          output, status = Open3.capture2e(env, File.join(ROOT, "bin/facet"), "schema", "install", name, chdir: app)
          assert status.success?, output
          %w[up down].each do |direction|
            assert_equal File.binread(File.join(ROOT, "framework/facet", template, "schema", "#{dialect}.#{direction}.sql")),
                         File.binread(File.join(app, "migrations", "#{migration}.#{direction}.sql"))
          end
        end
      end
    end
  end

  def test_unknown_schema_lists_supported_names
    output, status = Open3.capture2e(File.join(ROOT, "bin/facet"), "schema", "install", "unknown")
    refute status.success?
    assert_includes output, "Unknown schema"
    %w[sessions rate-limits jobs cache].each { |name| assert_includes output, name }
  end
end
