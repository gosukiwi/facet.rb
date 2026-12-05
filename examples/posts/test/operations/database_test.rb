require "tmpdir"
require_relative "../../infrastructure/database"

test "configures SQLite connections using the runtime engine version" do
  ENV.delete("POSTS_SQLITE_SYNCHRONOUS")
  Dir.mktmpdir("posts-sqlite") do |directory|
    database = Infrastructure::Database.open(File.join(directory, "posts.sqlite3"))
    wal_supported = SQLite3.libversion >= 3_051_003
    assert_equal wal_supported ? "wal" : "delete", database.get_first_value("PRAGMA journal_mode")
    assert_equal 1, database.get_first_value("PRAGMA foreign_keys")
    assert_equal 100, database.get_first_value("PRAGMA busy_timeout")
    if wal_supported
      assert_equal 2, database.get_first_value("PRAGMA synchronous")
      assert_equal 1000, database.get_first_value("PRAGMA wal_autocheckpoint")
    end
  ensure
    database.close if database
  end
end

test "allows NORMAL durability and rejects unsupported SQLite settings" do
  Dir.mktmpdir("posts-sqlite") do |directory|
    path = File.join(directory, "posts.sqlite3")
    ENV["POSTS_SQLITE_SYNCHRONOUS"] = "NORMAL"
    database = Infrastructure::Database.open(path)
    if SQLite3.libversion >= 3_051_003
      assert_equal 1, database.get_first_value("PRAGMA synchronous")
    end
    database.close

    ENV["POSTS_SQLITE_SYNCHRONOUS"] = "OFF"
    message = begin
      extra_database = Infrastructure::Database.open(path)
      extra_database.close
      ""
    rescue ArgumentError => error
      error.message
    end
    assert_includes message, "POSTS_SQLITE_SYNCHRONOUS"
  end
end

test "keeps in-memory SQLite databases in memory journal mode" do
  ENV.delete("POSTS_SQLITE_SYNCHRONOUS")
  database = Infrastructure::Database.open(":memory:")
  assert_equal "memory", database.get_first_value("PRAGMA journal_mode")
  assert_equal 100, database.get_first_value("PRAGMA busy_timeout")
ensure
  database.close if database
end
