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
      output, status = Open3.capture2e(File.join(ROOT, "bin/facet"), "schema", "install", "jobs", chdir: app)
      assert status.success?, output
      base = File.join(app, "migrations/010_background_jobs.sql")
      override = File.join(app, "migrations/postgresql/010_background_jobs.sql")
      assert_equal File.read(File.join(ROOT, "framework/facet/jobs/schema/sqlite.sql")), File.read(base)
      assert_equal File.read(File.join(ROOT, "framework/facet/jobs/schema/postgresql.sql")), File.read(override)
      assert_includes output, "migrations/010_background_jobs.sql"
      File.write(base, "user changes")
      File.delete(override)
      output, status = Open3.capture2e(File.join(ROOT, "bin/facet"), "schema", "install", "jobs", chdir: app)
      assert status.success?, output
      assert_equal "user changes", File.read(base)
      assert File.file?(override)
      output, status = Open3.capture2e(File.join(ROOT, "bin/facet"), "schema", "install", "jobs", chdir: app)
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
      output, status = Open3.capture2e(File.join(ROOT, "bin/facet"), "schema", "install", "jobs", chdir: app)
      assert status.success?, output
      assert_equal "custom schema", File.read(File.join(app, "migrations/001_background_jobs.sql"))
      File.delete(File.join(runtime, "facet/jobs/schema/postgresql.sql"))
      output, status = Open3.capture2e(File.join(ROOT, "bin/facet"), "schema", "install", "jobs", chdir: app)
      refute status.success?
      assert_includes output, "Missing background jobs schema in resolved Facet runtime"
    end
  end

  def test_rejects_directory_at_override_before_creating_base
    skip "Set SPINEL_DIR" unless ENV["SPINEL_DIR"]
    Dir.mktmpdir("facet install ") do |app|
      File.write(File.join(app, "spin.toml"), "[package]\nname = \"jobs-conflict\"\n[dependencies]\nfacet = { path = #{File.join(ROOT, 'framework').dump} }\n")
      FileUtils.mkdir_p(File.join(app, "migrations/postgresql/001_background_jobs.sql"))
      output, status = Open3.capture2e(File.join(ROOT, "bin/facet"), "schema", "install", "jobs", chdir: app)
      refute status.success?, output
      assert_includes output, "not a regular file"
      refute File.exist?(File.join(app, "migrations/001_background_jobs.sql"))
    end
  end

  def test_failed_second_publication_removes_only_installer_files
    skip "Set SPINEL_DIR" unless ENV["SPINEL_DIR"]
    Dir.mktmpdir("facet install ") do |app|
      File.write(File.join(app, "spin.toml"), "[package]\nname = \"jobs-fail\"\n[dependencies]\nfacet = { path = #{File.join(ROOT, 'framework').dump} }\n")
      FileUtils.mkdir_p(File.join(app, "migrations"))
      File.write(File.join(app, "migrations/001_existing.sql"), "keep")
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
        Facet::SchemaInstall.new(Dir.pwd, :jobs).run
      RUBY
      output, status = Open3.capture2e(RbConfig.ruby, "-e", script, chdir: app)
      refute status.success?, output
      assert_includes output, "simulated publish failure"
      assert_equal "keep", File.read(File.join(app, "migrations/001_existing.sql"))
      refute File.exist?(File.join(app, "migrations/002_background_jobs.sql"))
      refute File.exist?(File.join(app, "migrations/postgresql/002_background_jobs.sql"))
      assert_empty Dir.glob(File.join(app, "migrations/**/.facet-jobs-*"))
    end
  end

  def test_rejects_blank_existing_migration_and_orphan_override_in_bracketed_path
    skip "Set SPINEL_DIR" unless ENV["SPINEL_DIR"]
    Dir.mktmpdir do |root|
      app = File.join(root, "facet[brackets] space")
      FileUtils.mkdir_p(File.join(app, "migrations/postgresql"))
      File.write(File.join(app, "spin.toml"), "[package]\nname = \"jobs-conflict\"\n[dependencies]\nfacet = { path = #{File.join(ROOT, 'framework').dump} }\n")
      base = File.join(app, "migrations/001_background_jobs.sql")
      File.write(base, "")
      output, status = Open3.capture2e(File.join(ROOT, "bin/facet"), "schema", "install", "jobs", chdir: app)
      refute status.success?, output
      assert_includes output, "empty"
      File.delete(base)
      File.write(File.join(app, "migrations/postgresql/001_background_jobs.sql"), "existing")
      output, status = Open3.capture2e(File.join(ROOT, "bin/facet"), "schema", "install", "jobs", chdir: app)
      refute status.success?, output
      assert_includes output, "Conflicting background jobs migrations"
      assert_includes output, "facet schema install jobs"
      refute File.exist?(base)
    end
  end

  def test_interruption_leaves_complete_migration_that_rerun_repairs
    skip "Set SPINEL_DIR" unless ENV["SPINEL_DIR"]
    Dir.mktmpdir do |app|
      File.write(File.join(app, "spin.toml"), "[package]\nname = \"jobs-interrupt\"\n[dependencies]\nfacet = { path = #{File.join(ROOT, 'framework').dump} }\n")
      script = <<~RUBY
        require #{File.join(ROOT, "framework/schema_install").dump}
        class << File
          alias original_link link
          def link(source, target)
            original_link(source, target)
            Process.kill("KILL", Process.pid)
          end
        end
        Facet::SchemaInstall.new(Dir.pwd, :jobs).run
      RUBY
      _, status = Open3.capture2e(RbConfig.ruby, "-e", script, chdir: app)
      refute status.success?
      base = File.join(app, "migrations/001_background_jobs.sql")
      assert_equal File.read(File.join(ROOT, "framework/facet/jobs/schema/sqlite.sql")), File.read(base)
      output, status = Open3.capture2e(File.join(ROOT, "bin/facet"), "schema", "install", "jobs", chdir: app)
      assert status.success?, output
      assert_equal File.read(File.join(ROOT, "framework/facet/jobs/schema/postgresql.sql")), File.read(File.join(app, "migrations/postgresql/001_background_jobs.sql"))
    end
  end

end
