require 'minitest/autorun'
require 'open3'
require 'tmpdir'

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
      assert_equal '.githooks', Open3.capture2('git', 'config', '--local', 'core.hooksPath', chdir: app).first.strip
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
      output, status = Open3.capture2e(CLI, 'start', chdir: parent)
      refute status.success?
      assert_includes output, 'starter app root'
    end
  end

end
