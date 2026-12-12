# frozen_string_literal: false

require 'minitest/autorun'
require 'sqlite3'
require_relative '../operations/posts'
require_relative '../repositories/posts'

class PostSearchTest < Minitest::Test
  def test_search_matches_literal_titles_and_limits_the_newest_results
    SQLite3::Database.new(':memory:') do |db|
      operations = PostOperations.new(seed_search_posts(db))
      assert_equal ['My 100%_Ruby book', '100%_Ruby'], operations.search_posts('  100%_rUBY ').map(&:title)
      assert_equal ['My 100%_Ruby book'], operations.search_posts('ruby', 1).map(&:title)
    end
  end

  private

  def seed_search_posts(db)
    migrate(db)
    db.execute("INSERT INTO authors (email, salt, password_hash) VALUES ('author@example.org', 'fixture', 'fixture')")
    posts = PostsRepository.new(db)
    posts.publish(posts.insert(1, '100%_Ruby', 'first'), 1)
    posts.publish(posts.insert(1, '100zzRuby', '100%_Ruby'), 1)
    posts.publish(posts.insert(1, 'My 100%_Ruby book', 'second'), 1)
    posts.insert(1, 'Hidden 100%_Ruby', 'draft')
    posts
  end

  def migrate(db)
    Dir.glob('../migrations/*.up.sql', base: __dir__).sort.each do |path|
      db.execute_batch2(File.read(File.expand_path(path, __dir__)))
    end
  end
end
