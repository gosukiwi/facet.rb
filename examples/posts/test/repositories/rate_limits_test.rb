# frozen_string_literal: true

require 'minitest/autorun'
require 'facet/database'
require_relative '../disposable_database'
require_relative '../../repositories/rate_limits'

class RateLimitsTest < Minitest::Test
  include DisposableDatabase

  def test_consumes_until_limit_and_resets_after_expiry
    with_store do |store, _db, clock|
      assert_nil store.consume('login', 'client', 2, 10)
      assert_nil store.consume('login', 'client', 2, 10)
      assert_equal 10, store.consume('login', 'client', 2, 10)
      clock[0] += 10_000
      assert_nil store.consume('login', 'client', 2, 10)
    end
  end

  def test_policy_isolation_and_rounding_without_extending_deadline
    with_store do |store, _db, clock|
      assert_nil store.consume('login', 'client', 1, 3)
      assert_nil store.consume('signup', 'client', 1, 3)
      clock[0] += 1001
      assert_equal 2, store.consume('login', 'client', 1, 3)
      clock[0] += 1998
      assert_equal 1, store.consume('login', 'client', 1, 3)
      clock[0] += 1
      assert_nil store.consume('login', 'client', 1, 3)
    end
  end

  def test_prunes_only_expired_rows_in_bounded_batches
    with_store do |store, db, clock|
      105.times do |i|
        db.execute('INSERT INTO rate_limits VALUES ($1, $2, $3, $4)', ['old', i.to_s, 1, clock[0] - 1])
      end
      assert_nil store.consume('active', 'client', 1, 10)
      assert_equal 5, db.execute("SELECT count(*) FROM rate_limits WHERE policy = 'old'").first[0].to_i
      assert_equal 10, store.consume('active', 'client', 1, 10)
      assert_equal 0, db.execute("SELECT count(*) FROM rate_limits WHERE policy = 'old'").first[0].to_i
    end
  end

  def test_independent_connections_compete_for_last_permit
    with_store do |store, _db, clock, url|
      assert_nil store.consume('login', 'client', 2, 10)
      other_db = Facet::Database.from_env(environment: Facet::Environment.new('FACET_DATABASE' => url))
      other = PostsRateLimitStore.new(other_db, clock: -> { clock[0] })
      gate = Queue.new
      threads = [store, other].map do |candidate|
        Thread.new { gate.pop; candidate.consume('login', 'client', 2, 10) }
      end
      2.times { gate << true }
      assert_equal [nil, 10], threads.map(&:value).sort_by { |value| value || 0 }
    ensure
      other_db&.close
    end
  end

  private

  def with_store
    with_database do |url|
      db = Facet::Database.from_env(environment: Facet::Environment.new('FACET_DATABASE' => url))
      dialect = ENV['FACET_TEST_PG_URL'] ? 'postgresql/' : ''
      File.read(File.expand_path("../../migrations/#{dialect}006_rate_limits.sql", __dir__)).split(';').each do |sql|
        db.execute(sql) unless sql.strip.empty?
      end
      clock = [1_000_000]
      yield PostsRateLimitStore.new(db, clock: -> { clock[0] }), db, clock, url
    ensure
      db&.close
    end
  end
end
