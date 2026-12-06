# frozen_string_literal: false

require 'minitest/autorun'
require 'tmpdir'
require_relative '../application'

class PostsEnvironmentTest < Minitest::Test
  def test_injected_database_settings_select_path_and_synchronous_mode
    Dir.mktmpdir do |directory|
      variables = { 'FACET_DATABASE' => File.join(directory, 'posts.sqlite3'),
                    'POSTS_SQLITE_SYNCHRONOUS' => 'NORMAL' }
      environment = Facet::Environment.new(variables)
      database = Facet::Database.from_env(environment: environment, sqlite_synchronous_key: 'POSTS_SQLITE_SYNCHRONOUS')
      database.execute('CREATE TABLE records (id INTEGER)')
      assert File.exist?(variables.fetch('FACET_DATABASE'))
      assert_equal [[1]], database.execute('PRAGMA synchronous') if SQLite3.libversion >= 3_051_003
    ensure
      database.close if database
    end
  end
end
