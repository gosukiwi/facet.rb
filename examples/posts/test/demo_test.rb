# frozen_string_literal: false

require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require 'sqlite3'
require_relative '../application'

class DemoTest < Minitest::Test
  SEED = File.expand_path('../bin/seed-demo', __dir__)

  def test_application_database_uses_environment_instead_of_positional_path
    Dir.mktmpdir do |directory|
      selected = File.join(directory, 'selected.sqlite3')
      ignored = File.join(directory, 'ignored.sqlite3')
      with_database_path(selected) { create_selected_table(directory, ignored) }
      assert File.exist?(selected)
      refute File.exist?(ignored)
    end
  end

  def test_application_database_requires_a_nonempty_environment_value
    previous = ENV['FACET_DATABASE']
    ENV.delete('FACET_DATABASE')
    assert_nil Application.database('build', [])
    ENV['FACET_DATABASE'] = ''
    error = assert_raises(RuntimeError) { Application.database('build', []) }
    assert_equal 'FACET_DATABASE must name a database', error.message
  ensure
    ENV['FACET_DATABASE'] = previous
  end

  def test_seeding_creates_a_private_draft_and_a_published_post_in_a_new_database
    Dir.mktmpdir do |directory|
      path = File.join(directory, 'demo.sqlite3')
      email, password = seed_with_production_settings(directory, path)
      with_database_path(path) do
        operations = Application.operations(directory, [])
        author_id = operations.accounts.login(email, password).author_id
        assert_demo_posts(operations, author_id)
        assert_reseeding_keeps_posts(path, operations, author_id)
      end
    end
  end

  private

  def create_selected_table(directory, ignored)
    database = Application.database(directory, [ignored])
    database.execute('CREATE TABLE selected (id INTEGER)')
  ensure
    database&.close
  end

  def with_database_path(path)
    previous = ENV['FACET_DATABASE']
    ENV['FACET_DATABASE'] = path
    yield
  ensure
    ENV['FACET_DATABASE'] = previous
  end

  def seed_with_production_settings(directory, path)
    sentinel = File.join(directory, 'production.sqlite3')
    prepare_production_settings(directory, sentinel)
    original = File.binread(sentinel)
    environment = { 'FACET_ENV' => 'production', 'FACET_DATABASE' => nil, 'FACET_ENV_FILE' => 'posts.env' }
    output, error, status = Open3.capture3(environment, RbConfig.ruby, SEED, path, chdir: directory)
    assert_equal original, File.binread(sentinel)
    assert status.success?, error
    output.lines.map { |line| line.split(': ', 2).last.strip }
  end

  def prepare_production_settings(directory, sentinel)
    SQLite3::Database.new(sentinel) { |db| db.execute('CREATE TABLE existing_data (id INTEGER)') }
    File.write(File.join(directory, 'posts.env'), "FACET_DATABASE=#{sentinel}\nFACET_MAIL_MODE=off\n")
  end

  def assert_demo_posts(operations, author_id)
    assert_operator author_id, :>, 0
    assert_equal 1, operations.posts.list_posts.size
    posts = operations.posts.author_posts(author_id)
    assert_equal 2, posts.size
    assert_hidden_draft(operations.posts, posts)
  end

  def assert_hidden_draft(operations, posts)
    private_post = posts.find { |post| !post.published }
    assert_nil operations.find_post(private_post.id.to_s, 0)
  end

  def assert_reseeding_keeps_posts(path, operations, author_id)
    _output, _error, status = Open3.capture3(RbConfig.ruby, SEED, path)
    refute status.success?
    assert_equal 2, operations.posts.author_posts(author_id).size
  end
end
