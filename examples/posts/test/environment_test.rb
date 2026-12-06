# frozen_string_literal: false

require 'minitest/autorun'
require 'tmpdir'
require_relative '../application'

class PostsEnvironmentTest < Minitest::Test
  def test_injected_database_settings_select_path_and_synchronous_mode
    Dir.mktmpdir do |directory|
      path = File.join(directory, 'posts.sqlite3')
      database = open_configured_database(path)
      database.execute('CREATE TABLE records (id INTEGER)')
      assert File.exist?(path)
      assert_equal [[1]], database.execute('PRAGMA synchronous') if SQLite3.libversion >= 3_051_003
    ensure
      database&.close
    end
  end

  private

  def open_configured_database(path)
    environment = Facet::Environment.new({ 'FACET_DATABASE' => path, 'POSTS_SQLITE_SYNCHRONOUS' => 'NORMAL' })
    Facet::Database.from_env(environment: environment, sqlite_synchronous_key: 'POSTS_SQLITE_SYNCHRONOUS')
  end
end
