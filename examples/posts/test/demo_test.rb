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
      previous = ENV['FACET_DATABASE']
      ENV['FACET_DATABASE'] = selected
      database = Application.database(directory, [ignored])
      database.execute('CREATE TABLE selected (id INTEGER)')
      database.close
      assert File.exist?(selected)
      refute File.exist?(ignored)
    ensure
      ENV['FACET_DATABASE'] = previous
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
      sentinel = File.join(directory, 'production.sqlite3')
      SQLite3::Database.new(sentinel) { |db| db.execute('CREATE TABLE existing_data (id INTEGER)') }
      original = File.binread(sentinel)
      settings = File.join(directory, 'posts.env')
      File.write(settings, "FACET_DATABASE=#{sentinel}\nPOSTS_MAIL_MODE=off\n")
      production = { 'FACET_ENV' => 'production', 'FACET_DATABASE' => nil, 'FACET_ENV_FILE' => 'posts.env' }
      output, error, status = Open3.capture3(production, RbConfig.ruby, SEED, path, chdir: directory)
      assert_equal original, File.binread(sentinel)
      assert status.success?, error
      email, password = output.lines.map { |line| line.split(': ', 2).last.strip }
      previous = ENV['FACET_DATABASE']
      ENV['FACET_DATABASE'] = path
      operations = Application.operations(directory, [])
      author_id = operations.accounts.login(email, password).author_id
      assert_operator author_id, :>, 0
      public_posts = operations.posts.list_posts
      assert_equal 1, public_posts.size
      posts = operations.posts.author_posts(author_id)
      assert_equal 2, posts.size
      private_post = posts.find { |post| !post.published }
      assert_nil operations.posts.find_post(private_post.id.to_s, 0)

      _output, _error, status = Open3.capture3(RbConfig.ruby, SEED, path)
      refute status.success?
      assert_equal 2, operations.posts.author_posts(author_id).size
    ensure
      ENV['FACET_DATABASE'] = previous
    end
  end
end
