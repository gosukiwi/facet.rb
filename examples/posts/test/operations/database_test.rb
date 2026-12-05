require "tmpdir"
require_relative "../../infrastructure/database"

if ARGV.first == "--open-sqlite"
  puts "ready"
  STDOUT.flush
  database = Infrastructure::Database.open(ARGV.fetch(1))
  assert_equal "wal", database.get_first_value("PRAGMA journal_mode")
  assert_equal 100, database.get_first_value("PRAGMA busy_timeout")
  database.close
  exit 0
end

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

if SQLite3.libversion >= 3_051_003
  test "waits for a previous writer before enabling WAL" do
    Dir.mktmpdir("posts-sqlite") do |directory|
      path = File.join(directory, "posts.sqlite3")
      existing = SQLite3::Database.new(path)
      assert_equal "delete", existing.get_first_value("PRAGMA journal_mode")
      existing.execute("CREATE TABLE old_data (id INTEGER)")
      existing.execute("BEGIN IMMEDIATE")
      ready, signal = IO.pipe
      pid = Process.spawn([$PROGRAM_NAME, $PROGRAM_NAME], "--open-sqlite", path, out: signal)
      signal.close
      assert_equal "ready\n", ready.gets
      sleep 0.4
      existing.rollback
      _, status = Process.waitpid2(pid)
      pid = nil
      assert_equal true, status.success?
    ensure
      signal.close if signal && !signal.closed?
      ready.close if ready
      existing.close if existing
      Process.waitpid(pid) if pid
    end
  end
end
