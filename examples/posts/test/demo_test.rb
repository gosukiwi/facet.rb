require "minitest/autorun"
require "open3"
require "tmpdir"
require_relative "../application"

class DemoTest < Minitest::Test
  SEED = File.expand_path("../bin/seed-demo", __dir__)

  def test_seeding_creates_a_private_draft_and_a_published_post_in_a_new_database
    Dir.mktmpdir do |directory|
      path = File.join(directory, "demo.sqlite3")
      sentinel = File.join(directory, "production.sqlite3")
      SQLite3::Database.new(sentinel) { |db| db.execute("CREATE TABLE existing_data (id INTEGER)") }
      original = File.binread(sentinel)
      production = {"FACET_ENV" => "production", "FACET_DATABASE" => sentinel}
      output, error, status = Open3.capture3(production, RbConfig.ruby, SEED, path)
      assert_equal original, File.binread(sentinel)
      assert status.success?, error
      email, password = output.lines.map { |line| line.split(": ", 2).last.strip }
      operations = Application.operations(directory, [path])
      token = operations.accounts.login(email, password, "").token
      author_id = operations.accounts.author_id(token)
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
    end
  end
end
