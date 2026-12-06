require "minitest/autorun"
require "tmpdir"
require "fileutils"
require "open3"

class SchemaInstallTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)

  def test_installs_session_and_rate_limit_migration_pairs
    skip "Set SPINEL_DIR" unless ENV["SPINEL_DIR"]
    Dir.mktmpdir do |app|
      File.write(File.join(app, "spin.toml"), "[package]\nname = \"schema-install\"\n[dependencies]\nfacet = { path = #{File.join(ROOT, 'framework').dump} }\n")
      [["sessions", "session", "001_sessions.sql"], ["rate-limits", "rate_limit", "002_rate_limits.sql"]].each do |name, template, migration|
        output, status = Open3.capture2e(File.join(ROOT, "bin/facet"), "schema", "install", name, chdir: app)
        assert status.success?, output
        [["sqlite", "migrations"], ["postgresql", "migrations/postgresql"]].each do |dialect, directory|
          assert_equal File.read(File.join(ROOT, "framework/facet", template, "schema", "#{dialect}.sql")),
                       File.read(File.join(app, directory, migration))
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
