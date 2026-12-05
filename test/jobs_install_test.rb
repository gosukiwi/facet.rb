require "minitest/autorun"
require "tmpdir"
require "fileutils"
require "open3"

class JobsInstallTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)

  def test_installs_next_version_and_safely_repairs_or_reuses_it
    skip "Set SPINEL_DIR" unless ENV["SPINEL_DIR"]
    Dir.mktmpdir("facet install ") do |app|
      File.write(File.join(app, "spin.toml"), "[package]\nname = \"jobs-install\"\n[dependencies]\nfacet = { path = #{File.join(ROOT, 'framework').dump} }\n")
      FileUtils.mkdir_p(File.join(app, "migrations"))
      File.write(File.join(app, "migrations/009_existing.sql"), "existing")
      output, status = Open3.capture2e(File.join(ROOT, "bin/facet"), "jobs", "install", chdir: app)
      assert status.success?, output
      base = File.join(app, "migrations/010_background_jobs.sql")
      override = File.join(app, "migrations/postgresql/010_background_jobs.sql")
      assert_equal File.read(File.join(ROOT, "framework/facet/jobs/schema/sqlite.sql")), File.read(base)
      assert_equal File.read(File.join(ROOT, "framework/facet/jobs/schema/postgresql.sql")), File.read(override)
      assert_includes output, "migrations/010_background_jobs.sql"
      File.write(base, "user changes")
      File.delete(override)
      output, status = Open3.capture2e(File.join(ROOT, "bin/facet"), "jobs", "install", chdir: app)
      assert status.success?, output
      assert_equal "user changes", File.read(base)
      assert File.file?(override)
      output, status = Open3.capture2e(File.join(ROOT, "bin/facet"), "jobs", "install", chdir: app)
      assert status.success?, output
      assert_equal ["009_existing.sql", "010_background_jobs.sql"], Dir.children(File.join(app, "migrations")).grep(/\.sql\z/).sort
      assert_includes output, "./build/server worker"
    end
  end
  def test_uses_resolved_runtime_and_rejects_missing_templates
    skip "Set SPINEL_DIR" unless ENV["SPINEL_DIR"]
    Dir.mktmpdir("facet runtime ") do |app|
      runtime = File.join(app, "custom runtime")
      FileUtils.cp_r(File.join(ROOT, "framework"), runtime)
      schema = File.join(runtime, "facet/jobs/schema/sqlite.sql")
      File.write(schema, "custom schema")
      File.write(File.join(app, "spin.toml"), "[package]\nname = \"jobs-runtime\"\n[dependencies]\nfacet = { path = #{runtime.dump} }\n")
      output, status = Open3.capture2e(File.join(ROOT, "bin/facet"), "jobs", "install", chdir: app)
      assert status.success?, output
      assert_equal "custom schema", File.read(File.join(app, "migrations/001_background_jobs.sql"))
      File.delete(File.join(runtime, "facet/jobs/schema/postgresql.sql"))
      output, status = Open3.capture2e(File.join(ROOT, "bin/facet"), "jobs", "install", chdir: app)
      refute status.success?
      assert_includes output, "Missing background jobs schema in resolved Facet runtime"
    end
  end

end
