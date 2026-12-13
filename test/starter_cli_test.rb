require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require 'fileutils'

class StarterCLITest < Minitest::Test
  CLI = File.expand_path('../bin/facet', __dir__)

  def test_new_creates_a_git_app_with_runtime_and_default_database
    Dir.mktmpdir do |parent|
      output, status = Open3.capture2e(CLI, 'new', 'my-app', stdin_data: "\n", chdir: parent)
      assert status.success?, output
      app = File.join(parent, 'my-app')
      assert File.directory?(File.join(app, '.git'))
      assert_equal File.realpath(File.join(__dir__, '../framework')), File.realpath(File.join(app, '.facet/runtime'))
      assert_includes File.read(File.join(app, 'spin.toml')), 'name = "my-app"'
      layout = File.read(File.join(app, 'app/layout.rbx'))
      assert_match(%r{<JavaScriptImportMap />\s*<FacetRuntime />}, layout)
      assert_equal '.githooks', Open3.capture2('git', 'config', '--local', 'core.hooksPath', chdir: app).first.strip
    end
  end
  def test_starter_includes_deployment_and_database_guides
    %w[SQLite PostgreSQL].each do |database|
      Dir.mktmpdir do |parent|
        output, status = Open3.capture2e(CLI, 'new', 'app', stdin_data: "#{database}\n", chdir: parent)
        assert status.success?, output
        app = File.join(parent, 'app')
        %w[Dockerfile .dockerignore AGENTS.md README.md DATABASE.md spin.lock].each do |path|
          assert File.file?(File.join(app, path)), "missing #{path} for #{database}"
        end
        assert_includes File.read(File.join(app, 'README.md')), '(DATABASE.md)'
        guides = File.read(File.join(app, 'AGENTS.md')).scan(%r{\((\.facet/runtime/guide/[^)#]+)}).flatten
        assert_includes guides, '.facet/runtime/guide/views-and-browser.md'
        guides.each do |guide|
          assert File.file?(File.join(app, guide)), "missing #{guide} for #{database}"
        end
        assert_includes File.read(File.join(app, 'DATABASE.md')), database
        assert Open3.capture2('git', 'check-ignore', '-q', '.facet-dist/archive', chdir: app).last.success?
      end
    end
  end

  def test_prompts_validate_and_cancel_without_creating_a_directory
    Dir.mktmpdir do |parent|
      output, status = Open3.capture2e(CLI, 'new', stdin_data: "Bad\nvalid-app\nbad\nPostgreSQL\n", chdir: parent)
      assert status.success?, output
      assert_includes output, 'lowercase'
      assert_includes output, 'Choose SQLite or PostgreSQL'
      assert File.directory?(File.join(parent, 'valid-app'))
      output, status = Open3.capture2e(CLI, 'new', 'another', stdin_data: '', chdir: parent)
      refute status.success?
      assert_includes output, 'Cancelled'
      refute File.exist?(File.join(parent, 'another'))
      output, status = Open3.capture2e(CLI, 'new', '../escape', stdin_data: '', chdir: parent)
      refute status.success?
      assert_includes output, 'lowercase'
    end
  end

  def test_existing_destinations_are_never_modified
    Dir.mktmpdir do |parent|
      Dir.mkdir(File.join(parent, 'taken'))
      File.write(File.join(parent, 'taken', 'keep'), 'unchanged')
      File.symlink('missing', File.join(parent, 'dangling'))
      %w[taken dangling].each do |name|
        output, status = Open3.capture2e(CLI, 'new', name, stdin_data: "\n", chdir: parent)
        refute status.success?
        assert_includes output, 'already exists'
      end
      assert_equal 'unchanged', File.read(File.join(parent, 'taken', 'keep'))
      assert File.symlink?(File.join(parent, 'dangling'))
    end
  end

  def test_start_is_idempotent_and_preserves_conflicts
    Dir.mktmpdir do |parent|
      output, status = Open3.capture2e(CLI, 'new', 'app', stdin_data: "\n", chdir: parent)
      assert status.success?, output
      app = File.join(parent, 'app')
      output, status = Open3.capture2e(CLI, 'start', chdir: app)
      assert status.success?, output
      system('git', 'config', '--local', 'core.hooksPath', 'custom', chdir: app, exception: true)
      output, status = Open3.capture2e(CLI, 'start', chdir: app)
      refute status.success?
      assert_includes output, 'custom'
      assert_equal 'custom', Open3.capture2('git', 'config', '--local', 'core.hooksPath', chdir: app).first.strip
      system('git', 'config', '--local', 'core.hooksPath', '.githooks ', chdir: app, exception: true)
      output, status = Open3.capture2e(CLI, 'start', chdir: app)
      refute status.success?, output
      assert_includes output, 'Conflicting core.hooksPath'
      assert_equal ".githooks \0", Open3.capture2('git', 'config', '--null', '--local', '--get',
                                                  'core.hooksPath', chdir: app).first
      output, status = Open3.capture2e(CLI, 'start', chdir: parent)
      refute status.success?
      assert_includes output, 'starter app root'
    end
  end

  def test_start_rejects_symlinked_runtime_parent_and_dangling_runtime
    Dir.mktmpdir do |parent|
      output, status = Open3.capture2e(CLI, 'new', 'app', stdin_data: "\n", chdir: parent)
      assert status.success?, output
      app = File.join(parent, 'app')
      FileUtils.remove_entry(File.join(app, '.facet'))
      outside = File.join(parent, 'outside')
      Dir.mkdir(outside)
      File.symlink(outside, File.join(app, '.facet'))
      output, status = Open3.capture2e(CLI, 'start', chdir: app)
      refute status.success?, output
      assert_includes output, 'Conflicting runtime path'
      refute File.exist?(File.join(outside, 'runtime'))
      File.unlink(File.join(app, '.facet'))
      Dir.mkdir(File.join(app, '.facet'))
      File.symlink('missing', File.join(app, '.facet', 'runtime'))
      output, status = Open3.capture2e(CLI, 'start', chdir: app)
      refute status.success?, output
      assert_includes output, 'Conflicting runtime path'
      assert File.symlink?(File.join(app, '.facet', 'runtime'))
    end
  end

  def test_hook_runs_both_checks_and_blocks_either_failure
    Dir.mktmpdir do |parent|
      output, status = Open3.capture2e(CLI, 'new', 'app', stdin_data: "\n", chdir: parent)
      assert status.success?, output
      app = File.join(parent, 'app')
      hook = File.join(app, '.githooks', 'pre-push')
      assert File.executable?(hook)
      fake = File.join(parent, 'facet')
      File.write(fake, "#!/bin/sh\nprintf '%s\n' \"$*\" >> \"$HOOK_LOG\"\n[ \"$1\" != \"$FAIL_CHECK\" ]\n")
      File.chmod(0o755, fake)
      %w[format lint].each do |failure|
        log = File.join(parent, 'log')
        FileUtils.rm_f(log)
        env = { 'PATH' => "#{parent}:#{ENV.fetch('PATH')}", 'HOOK_LOG' => log, 'FAIL_CHECK' => failure }
        _, status = Open3.capture2e(env, hook, chdir: app)
        refute status.success?
        assert_equal ["format --check", "lint"], File.readlines(log, chomp: true)
      end
    end
  end

  def test_start_activates_a_clone_with_inherited_git_environment
    Dir.mktmpdir do |parent|
      output, status = Open3.capture2e(CLI, 'new', 'app', stdin_data: "\n", chdir: parent)
      assert status.success?, output
      app = File.join(parent, 'app')
      FileUtils.rm_rf(File.join(app, '.git'))
      FileUtils.rm_rf(File.join(app, '.facet'))
      foreign = File.join(parent, 'foreign')
      system('git', 'init', '--quiet', foreign, exception: true)
      env = { 'GIT_DIR' => File.join(foreign, '.git'), 'GIT_WORK_TREE' => foreign }
      output, status = Open3.capture2e(env, CLI, 'start', chdir: app)
      assert status.success?, output
      assert File.directory?(File.join(app, '.git'))
      assert File.symlink?(File.join(app, '.facet', 'runtime'))
      assert_equal '.githooks', Open3.capture2('git', 'config', '--local', 'core.hooksPath', chdir: app).first.strip
      refute Open3.capture2('git', 'config', '--local', '--get', 'core.hooksPath', chdir: foreign).last.success?
    end
  end

  def test_start_respects_effective_inherited_and_worktree_hooks
    Dir.mktmpdir do |parent|
      output, status = Open3.capture2e(CLI, 'new', 'app', stdin_data: "\n", chdir: parent)
      assert status.success?, output
      app = File.join(parent, 'app')
      system('git', 'config', '--local', '--unset', 'core.hooksPath', chdir: app, exception: true)
      included = File.join(parent, 'included')
      global = File.join(parent, 'global')
      File.write(included, "[core]\n  hooksPath = global-hooks\n")
      File.write(global, "[include]\n  path = #{included}\n")
      env = { 'GIT_CONFIG_GLOBAL' => global, 'GIT_CONFIG_NOSYSTEM' => '1' }
      output, status = Open3.capture2e(env, CLI, 'new', 'fresh', stdin_data: "\n", chdir: parent)
      assert status.success?, output
      fresh = File.join(parent, 'fresh')
      assert_equal '.githooks', Open3.capture2(env, 'git', 'config', '--local', 'core.hooksPath', chdir: fresh).first.strip
      assert_includes File.read(included), 'global-hooks'
      output, status = Open3.capture2e(env, CLI, 'start', chdir: app)
      refute status.success?, output
      assert_includes output, 'global-hooks'
      system('git', 'config', '--local', 'extensions.worktreeConfig', 'true', chdir: app, exception: true)
      system('git', 'config', '--worktree', 'core.hooksPath', 'worktree-hooks', chdir: app, exception: true)
      system('git', 'config', '--local', 'core.hooksPath', '.githooks', chdir: app, exception: true)
      output, status = Open3.capture2e(env, CLI, 'start', chdir: app)
      refute status.success?, output
      assert_includes output, 'worktree-hooks'
      system('git', 'config', '--local', 'core.hooksPath', 'local-custom', chdir: app, exception: true)
      system('git', 'config', '--worktree', 'core.hooksPath', '.githooks', chdir: app, exception: true)
      output, status = Open3.capture2e(env, CLI, 'start', chdir: app)
      refute status.success?, output
      assert_includes output, 'local-custom'
    end
  end

  def test_generated_toolchain_values_follow_the_runtime_pin
    Dir.mktmpdir do |parent|
      runtime = File.join(parent, 'runtime')
      FileUtils.cp_r(File.expand_path('../framework', __dir__), runtime)
      pin = File.join(runtime, 'build', 'toolchain.rb')
      source = File.read(pin).sub(/SPINEL_RELEASE = '[^']+'/,
                                  "SPINEL_RELEASE = '2099.01.01'")
      File.write(pin, source)
      output, status = Open3.capture2e(RbConfig.ruby, File.join(runtime, 'cli.rb'), 'new', 'pinned',
                                       stdin_data: "\n", chdir: parent)
      assert status.success?, output
      docker = File.read(File.join(parent, 'pinned', 'Dockerfile'))
      readme = File.read(File.join(parent, 'pinned', 'README.md'))
      assert_includes docker, 'ghcr.io/gosukiwi/facet-builder:2099.01.01'
      assert_includes readme, 'Spinel 2099.01.01'
    end
  end

end
