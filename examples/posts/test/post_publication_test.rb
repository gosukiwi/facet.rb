# frozen_string_literal: false

require 'minitest/autorun'
require 'sqlite3'
require_relative '../operations/posts'
require_relative '../repositories/posts'

class PostPublicationTest < Minitest::Test
  def setup
    @database = SQLite3::Database.new(':memory:')
    @database.execute('PRAGMA foreign_keys = ON')
    @database.execute_batch2(migration('001_create_posts.sql'))
    @database.execute('CREATE TABLE authors (id INTEGER PRIMARY KEY)')
    @database.execute('INSERT INTO authors VALUES (1), (2)')
    @database.execute_batch2(migration('003_post_publication.sql'))
    @posts = PostOperations.new(PostsRepository.new(@database))
  end

  def teardown
    @database.close
  end

  def test_drafts_are_private_and_owned
    assert_equal 401, @posts.create_draft(0, 'Hidden', 'Draft').status
    draft = @posts.create_draft(1, 'Hidden', 'Draft')
    assert_equal 201, draft.status
    assert_equal [draft.id], @posts.author_posts(1).map(&:id)
    assert_empty @posts.author_posts(2)
    assert_nil @posts.find_post(draft.id.to_s, 0)
    assert_nil @posts.find_post(draft.id.to_s, 2)
    assert_equal 'Hidden', @posts.find_post(draft.id.to_s, 1).title
    assert_empty @posts.list_posts
    assert_empty @posts.search_posts('Hidden')
  end

  def test_only_owner_changes_post_and_public_address_is_never_reassigned
    draft = @posts.create_draft(1, 'Original', 'Draft')
    id = draft.id.to_s
    [0, 2].each do |person|
      %w[publish edit delete].each do |action|
        assert_equal 404, @posts.change_post(id, person, action, 'Unauthorized', 'Change').status
      end
    end
    assert_equal 200, @posts.change_post(id, 1, 'publish', '', '').status
    assert_equal 404, @posts.change_post(id, 2, 'edit', 'Unauthorized', 'Change').status
    assert_equal 422, @posts.change_post(id, 1, 'edit', '', 'Changed').status
    assert_equal 200, @posts.change_post(id, 1, 'edit', 'Updated', 'Changed').status
    assert_equal 'Updated', @posts.find_post(id, 0).title
    assert_equal [draft.id], @posts.list_posts.map(&:id)
    assert_empty @posts.search_posts('Original')
    assert_equal [draft.id], @posts.search_posts('Updated').map(&:id)
    assert_equal 200, @posts.change_post(id, 1, 'delete', '', '').status
    assert_nil @posts.find_post(id, 1)
    assert_empty @posts.list_posts
    assert_empty @posts.search_posts('Updated')
    refute_equal draft.id, @posts.create_draft(1, 'Replacement', 'Other').id
  end

  private

  def migration(name)
    File.read(File.expand_path("../migrations/#{name}", __dir__))
  end
end
