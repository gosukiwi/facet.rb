require "minitest/autorun"
require_relative "../framework/facet/cache"

class CacheTest < Minitest::Test
  def test_read_write_and_delete_distinguish_falsey_values_from_misses
    cache = Facet::Cache::MemoryStore.new

    assert_nil cache.read("key")
    refute cache.delete("key")
    [false, 0, ""].each do |value|
      assert_equal true, cache.write("key", value, expires_in: 10)
      assert_equal value, cache.read("key")
    end
    assert_equal true, cache.delete("key")
    assert_nil cache.read("key")
    refute cache.delete("key")
  end

  def test_expiration_uses_a_monotonic_deadline_and_reclaims_space
    cache = Facet::Cache::MemoryStore.new(max_entries: 2, max_bytes: 5)
    now = 100.0
    cache.define_singleton_method(:monotonic_time) { now }

    assert cache.write("a", 1, expires_in: 10)
    assert cache.write("b", 1, expires_in: Rational(1, 2))
    now += 0.25
    assert_equal 1, cache.read("b")
    now += 0.25
    assert cache.write("c", 99, expires_in: 1)
    assert_equal 1, cache.read("a")
    assert_nil cache.read("b")
    now += 1
    refute cache.delete("c")
    assert_nil cache.read("c")
    assert cache.write("d", 99, expires_in: 1)
    assert_equal 1, cache.read("a")
  end

  def test_successful_reads_and_replacements_update_eviction_order
    cache = Facet::Cache::MemoryStore.new(max_entries: 2)
    assert cache.write("a", 1, expires_in: 10)
    assert cache.write("b", 2, expires_in: 10)
    assert_equal 1, cache.read("a")
    assert cache.write("c", 3, expires_in: 10)
    assert_nil cache.read("b")

    assert cache.write("a", 4, expires_in: 10)
    assert cache.write("d", 5, expires_in: 10)
    assert_nil cache.read("c")
    assert_equal 4, cache.read("a")
    assert_equal 5, cache.read("d")
  end

  def test_encoded_value_limit_and_total_byte_limit_include_utf8_and_json_escaping
    cache = Facet::Cache::MemoryStore.new(max_bytes: 8, max_value_bytes: 4)
    assert cache.write("é", "é", expires_in: 10)
    assert cache.write("z", 0, expires_in: 10)
    assert_equal "é", cache.read("é")
    refute cache.write("é", "abc", expires_in: 10)
    refute cache.write("lengthyy", 0, expires_in: 10)
    assert_equal "é", cache.read("é")
    assert cache.write("a", "\n", expires_in: 10)
    assert_nil cache.read("z")
    assert_nil cache.read("é")
    assert_equal "\n", cache.read("a")
  end

  def test_replacement_and_deletion_release_the_previous_byte_cost
    cache = Facet::Cache::MemoryStore.new(max_bytes: 6)
    assert cache.write("a", "abc", expires_in: 10)
    assert cache.write("a", 0, expires_in: 10)
    assert cache.write("b", "x", expires_in: 10)
    assert_equal 0, cache.read("a")
    assert cache.delete("b")
    assert cache.write("c", "x", expires_in: 10)
    assert_equal 0, cache.read("a")
    assert_equal "x", cache.read("c")
  end

  def test_keys_are_case_sensitive_utf8_strings_with_a_byte_limit
    cache = Facet::Cache::MemoryStore.new
    assert cache.write("é" * 512, 1, expires_in: 10)
    assert_equal 1, cache.read("é" * 512)
    assert cache.write("Key", 2, expires_in: 10)
    assert_nil cache.read("key")

    invalid_keys = [nil, :key, "", "a\0b", "é" * 513, "\xFF", "ā".encode("UTF-16LE")]
    invalid_keys.each do |key|
      assert_raises(ArgumentError) { cache.write(key, true, expires_in: 10) }
      assert_raises(ArgumentError) { cache.read(key) }
      assert_raises(ArgumentError) { cache.delete(key) }
    end
  end

  def test_ttl_and_capacity_must_be_positive
    cache = Facet::Cache::MemoryStore.new
    [0, -1, "1", nil, Float::INFINITY, Float::NAN, 1i].each do |ttl|
      assert_raises(ArgumentError) { cache.write("key", true, expires_in: ttl) }
    end
    [:max_entries, :max_bytes, :max_value_bytes].each do |name|
      [0, -1, 1.5, "1", nil].each do |limit|
        assert_raises(ArgumentError) { Facet::Cache::MemoryStore.new(**{name => limit}) }
      end
    end
  end

  def test_write_rejects_values_that_would_require_coercion
    cache = Facet::Cache::MemoryStore.new
    assert cache.write("key", "previous", expires_in: 10)

    cycle = []
    cycle << cycle
    [nil, :symbol, Object.new, Float::NAN, Float::INFINITY, Rational(1, 2), "\xFF",
      {symbol: 1}, {"nested" => [:symbol]}, cycle].each do |value|
      assert_raises(ArgumentError) { cache.write("key", value, expires_in: 10) }
    end
    assert_equal "previous", cache.read("key")
  end

  def test_write_rejects_duplicate_json_object_keys_after_encoding
    cache = Facet::Cache::MemoryStore.new
    latin_key = "é".encode("ISO-8859-1")
    identity_hash = {}.compare_by_identity
    identity_hash[+"same"] = nil
    identity_hash[+"same"] = 2

    latin_value = "café".encode("ISO-8859-1")
    assert cache.write("key", {latin_key => latin_value}, expires_in: 10)
    [{"é" => nil, latin_key => 2}, identity_hash].each do |object|
      assert_raises(ArgumentError) { cache.write("key", object, expires_in: 10) }
      assert_equal({"é" => "café"}, cache.read("key"))
    end
  end

  def test_write_serializes_data_without_calling_custom_json_methods
    cache = Facet::Cache::MemoryStore.new
    text = +"café"
    text.define_singleton_method(:to_json) { |*| "null" }
    list = [text, false, nil]
    list.define_singleton_method(:to_json) { |*| "null" }
    object = Class.new(Hash) do
      def to_json(*)
        "null"
      end
    end.new
    object["list"] = list

    assert cache.write("list", list, expires_in: 10)
    assert_equal ["café", false, nil], cache.read("list")
    assert cache.write("object", object, expires_in: 10)
    assert_equal({"list" => ["café", false, nil]}, cache.read("object"))
    assert cache.write("text", text, expires_in: 10)
    assert_equal "café", cache.read("text")
  end

  def test_writes_and_reads_do_not_share_mutable_keys_or_values
    cache = Facet::Cache::MemoryStore.new
    key = +"key"
    text = +"café"
    value = {"list" => [text, false, nil, 4, 1.5]}

    assert cache.write(key, value, expires_in: 10)
    key.replace("changed")
    text.replace("changed")
    value["list"].push(true)
    first = cache.read("key")
    assert_equal({"list" => ["café", false, nil, 4, 1.5]}, first)
    first["list"].first.replace("modified")
    first["list"].clear
    assert_equal({"list" => ["café", false, nil, 4, 1.5]}, cache.read("key"))
    assert_nil cache.read("changed")
  end

  def test_concurrent_operations_preserve_each_threads_entries_and_byte_budget
    cache = Facet::Cache::MemoryStore.new(max_entries: 4, max_bytes: 28)
    ready = Queue.new
    start = Queue.new
    workers = 4.times.map do |index|
      Thread.new do
        key = "key#{index}"
        ready << true
        start.pop
        200.times do |value|
          raise "write failed" unless cache.write(key, value, expires_in: 10)
          raise "read was inconsistent" unless cache.read(key) == value
          raise "delete failed" unless cache.delete(key)
        end
      end
    end
    4.times { ready.pop }
    4.times { start << true }
    workers.each(&:value)

    4.times { |index| assert cache.write("key#{index}", 999, expires_in: 10) }
    4.times { |index| assert_equal 999, cache.read("key#{index}") }
  end
end
