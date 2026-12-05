require "minitest/autorun"
require "sqlite3"
require_relative "../application"

class SessionStoreTest < Minitest::Test
  def setup
    @db = SQLite3::Database.new(":memory:")
    @db.execute_batch(File.read(File.expand_path("../migrations/002_accounts.sql", __dir__)))
    @db.execute("INSERT INTO authors (id, email, salt, password_hash) VALUES (1, 'a', 's', 'p')")
    @db.execute("INSERT INTO sessions VALUES ('old', 1, 100)")
    @db.execute_batch(File.read(File.expand_path("../migrations/004_sessions.sql", __dir__)))
    @store = PostsSessionStore.new(@db)
  end

  def test_migration_preserves_existing_sessions_and_updates_merge_without_revival
    assert_equal({"data" => {"author_id" => 1}, "expires_at" => 100}, @store.load("old"))
    @store.update_if_active("old", {"a" => [true, 1]}, 50)
    @store.update_if_active("old", {"b" => [true, 2]}, 50)
    assert_equal({"author_id" => 1, "a" => 1, "b" => 2}, @store.load("old")["data"])
    @store.delete("old")
    @store.update_if_active("old", {"a" => [true, 3]}, 50)
    assert_nil @store.load("old")
    @store.replace(nil, "expired", {}, 1)
    @store.replace(nil, "new", {"a" => 1}, 100)
    assert_nil @store.load("expired")
    @store.update_if_active("new", {"a" => [true, 4]}, 100)
    assert_equal 1, @store.load("new")["data"]["a"]
  end

  def test_overlapping_updates_merge_independent_keys
    other = PostsSessionStore.new(@db)
    database = InterleavedDatabase.new(@db) do
      other.update_if_active("old", {"second" => [true, 2]}, 50)
    end
    PostsSessionStore.new(database).update_if_active("old", {"first" => [true, 1]}, 50)

    assert database.interleaved?
    assert_equal({"author_id" => 1, "first" => 1, "second" => 2}, @store.load("old")["data"])
    assert_equal 100, @store.load("old")["expires_at"]
  end

  def test_replace_rolls_back_when_new_digest_already_exists
    @db.execute("INSERT INTO sessions (token_hash, data, expires_at) VALUES (?, ?, ?)",
                ["target", '{"existing":true}', 9_999_999_999])
    old = @store.load("old")
    target = @store.load("target")

    assert_raises(SQLite3::ConstraintException) do
      @store.replace("old", "target", {"replacement" => true}, 9_999_999_999)
    end
    assert_equal old, @store.load("old")
    assert_equal target, @store.load("target")
  end

  class InterleavedDatabase
    def initialize(database, &interleave)
      @database = database
      @interleave = interleave
    end

    def interleaved?
      @interleaved == true
    end

    def get_first_row(sql, parameters)
      row = @database.get_first_row(sql, parameters)
      if @interleave
        interleave = @interleave
        @interleave = nil
        interleave.call
        @interleaved = true
      end
      row
    end
  end

end
