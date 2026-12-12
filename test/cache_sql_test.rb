require "minitest/autorun"
require "sqlite3"
require_relative "../framework/facet/cache/sql"

class CacheSQLTest < Minitest::Test
  SCHEMA = File.expand_path("../framework/facet/cache/schema/sqlite.up.sql", __dir__)

  def setup
    @database = SQLite3::Database.new(":memory:")
    @database.execute_batch(File.read(SCHEMA))
    @store = Facet::Cache::SQLStore.new(@database, dialect: :sqlite)
  end

  def teardown
    @database.close
  end

  def test_reads_writes_replaces_and_deletes_bound_keys
    key = "é'; DROP TABLE facet_cache_entries; --"
    assert_nil @store.read(key)
    refute @store.delete(key)
    assert @store.write(key, false, expires_in: 60)
    assert_equal false, @store.read(key)
    assert_nil @store.read(key.upcase)

    value = {"items" => ["é\0", nil, false, 1.5]}
    assert @store.write(key, value, expires_in: 120)
    value["items"].clear
    @store.read(key)["items"].clear
    assert_equal({"items" => ["é\0", nil, false, 1.5]}, @store.read(key))
    assert_equal [["text", '{"items":["é\\u0000",null,false,1.5]}']], @database.execute(
      "SELECT typeof(payload), payload FROM facet_cache_entries WHERE cache_key = $1", [key]
    )

    assert @store.delete(key)
    assert_nil @store.read(key)
    refute @store.delete(key)
  end

  def test_ascii_only_keys_address_the_same_text_under_different_encodings
    assert @store.write("key".b, 1, expires_in: 60)
    assert_equal 1, @store.read("key")
    assert @store.write("key", 2, expires_in: 60)
    assert_equal 2, @store.read("key".b)
    assert_equal [["text"]], @database.execute("SELECT typeof(cache_key) FROM facet_cache_entries")
    assert @store.delete("key".b)
  end

  def test_oversize_and_invalid_values_leave_previous_entry_intact
    store = Facet::Cache::SQLStore.new(@database, dialect: :sqlite, max_value_bytes: 4)
    assert store.write("key", "é", expires_in: 60)
    refute store.write("key", "\0", expires_in: 1)
    assert_raises(ArgumentError) { store.write("key", nil, expires_in: 1) }
    assert_raises(ArgumentError) { store.write("key", {symbol: 1}, expires_in: 1) }
    assert_raises(ArgumentError) { store.write("key", 1, expires_in: Float::INFINITY) }
    assert_equal "é", store.read("key")
    assert_raises(ArgumentError) { store.write("key\0", true, expires_in: 60) }
    assert_raises(ArgumentError) { store.read("") }
    assert_raises(ArgumentError) { store.delete(nil) }
    assert_raises(ArgumentError) { Facet::Cache::SQLStore.new(@database, dialect: :sqlite, max_value_bytes: 0) }
    assert_raises(ArgumentError) { Facet::Cache::SQLStore.new(@database, dialect: :other) }
  end

  def test_replacement_uses_a_fresh_database_deadline
    assert @store.write("key", 1, expires_in: 1)
    assert @store.write("key", 2, expires_in: Rational(121, 2))
    remaining = @database.get_first_value(<<~SQL)
      SELECT expires_at - (julianday('now') - 2440587.5) * 86400.0
      FROM facet_cache_entries WHERE cache_key = 'key'
    SQL
    assert_in_delta 60.5, remaining, 1
    assert_equal 2, @store.read("key")
    @database.execute("UPDATE facet_cache_entries SET expires_at = 0")
    assert_nil @store.read("key")
    refute @store.delete("key")
  end

  def test_prune_removes_a_bounded_batch_of_expired_rows
    @database.execute(<<~SQL)
      INSERT INTO facet_cache_entries (cache_key, payload, expires_at)
      VALUES ('b', '1', 1), ('a', '1', 1), ('z', '1', 0), ('later', '1', 2)
    SQL
    assert @store.write("live", true, expires_in: 60)
    assert_nil @store.read("z")
    [0, -1, "1", 1.5].each do |limit|
      assert_raises(ArgumentError) { @store.prune(limit: limit) }
    end
    assert_equal 2, @store.prune(limit: 2)
    assert_equal %w[b later live], @database.execute("SELECT cache_key FROM facet_cache_entries ORDER BY cache_key").flatten
    assert_equal 2, @store.prune(limit: 2**64)
    assert_equal 0, @store.prune
    assert_equal true, @store.read("live")
  end

  def test_database_errors_propagate
    @database.execute("DROP TABLE facet_cache_entries")
    assert_raises(SQLite3::SQLException) { @store.read("key") }
    assert_raises(SQLite3::SQLException) { @store.write("key", 1, expires_in: 60) }
    assert_raises(SQLite3::SQLException) { @store.delete("key") }
    assert_raises(SQLite3::SQLException) { @store.prune }
  end
end
