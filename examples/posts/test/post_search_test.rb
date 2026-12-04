require "minitest/autorun"
require "sqlite3"
require_relative "../operations/posts"
require_relative "../repositories/posts"

class PostSearchTest < Minitest::Test
  def test_search_matches_literal_titles_and_limits_the_newest_results
    SQLite3::Database.new(":memory:") do |db|
      db.execute_batch(File.read(File.expand_path("../migrations/001_create_posts.sql", __dir__)))
      posts = PostsRepository.new(db)
      posts.insert("100%_Ruby", "first")
      posts.insert("100zzRuby", "100%_Ruby")
      posts.insert("My 100%_Ruby book", "second")
      operations = PostOperations.new(posts)
      assert_equal ["My 100%_Ruby book", "100%_Ruby"], operations.search_posts("  100%_rUBY ").map(&:title)
      assert_equal ["My 100%_Ruby book"], operations.search_posts("ruby", 1).map(&:title)
    end
  end
end
