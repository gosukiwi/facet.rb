# frozen_string_literal: true

require 'minitest/autorun'
require 'facet/database'
require_relative 'disposable_database'
require 'facet/rate_limit/sql'

# Shared database setup for rate limit tests.
module RateLimitTestHelpers
  private

  def insert_expired_row(db, clock)
    db.execute('INSERT INTO rate_limits VALUES ($1, $2, $3, $4)', ['old', 'key', 1, clock[0] - 1])
  end

  def insert_expired_rows(db, clock)
    105.times do |i|
      db.execute('INSERT INTO rate_limits VALUES ($1, $2, $3, $4)', ['old', i.to_s, 1, clock[0] - 1])
    end
  end

  def competing_results(store, other)
    gate = Queue.new
    threads = [store, other].map do |candidate|
      Thread.new do
        gate.pop
        candidate.consume('login', 'client', 2, 10)
      end
    end
    2.times { gate << true }
    threads.map(&:value).sort_by { |value| value || 0 }
  end

  def refresh_while_pruning(db, pruning_db, pruning_store, clock, url)
    pruning_pid = pruning_db.execute('SELECT pg_backend_pid()').first[0].to_i
    pruning = nil
    db.transaction do
      db.execute('UPDATE rate_limits SET expires_at = $1 WHERE policy = $2 AND key = $3',
                 [clock[0] + 10_000, 'old', 'key'])
      pruning = Thread.new { pruning_store.consume('other', 'key', 1, 10) }
      wait_for_blocked_connection(url, pruning_pid)
    end
    pruning
  end

  def admit_after_wait(db, waiting_db, clock, url)
    waiting_store = Facet::RateLimit::SQLStore.new(waiting_db, clock: -> { clock[0] })
    pid = waiting_db.execute('SELECT pg_backend_pid()').first[0].to_i
    waiting = nil
    db.transaction do
      db.execute('SELECT count FROM rate_limits WHERE policy = $1 AND key = $2 FOR UPDATE', %w[login client])
      waiting = Thread.new { waiting_store.consume('login', 'client', 2, 10) }
      wait_for_blocked_connection(url, pid)
      clock[0] += 10_000
    end
    waiting.value
  end

  def timed_out?(deadline)
    Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
  end

  def wait_for_blocked_connection(url, pid)
    PG.connect(url) do |observer|
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5
      loop do
        blocked = observer.exec_params('SELECT cardinality(pg_blocking_pids($1))', [pid]).getvalue(0, 0).to_i
        break if blocked.positive?
        raise 'Pruning did not block on the refreshed row' if timed_out?(deadline)

        sleep 0.01
      end
    end
  end

  def with_store
    with_database do |url|
      db = open_database(url)
      migrate_rate_limits(db)
      clock = [1_000_000]
      yield Facet::RateLimit::SQLStore.new(db, clock: -> { clock[0] }), db, clock, url
    ensure
      db&.close
    end
  end

  def open_database(url)
    Facet::Database.from_env(environment: Facet::Environment.new('FACET_DATABASE' => url))
  end

  def migrate_rate_limits(db)
    dialect = ENV['FACET_TEST_PG_URL'] ? 'postgresql/' : ''
    File.read(File.expand_path("../migrations/#{dialect}006_rate_limits.sql", __dir__)).split(';').each do |sql|
      db.execute(sql) unless sql.strip.empty?
    end
  end
end

# Exercises shared fixed-window limits on both database backends.
class RateLimitsTest < Minitest::Test
  include DisposableDatabase
  include RateLimitTestHelpers

  def test_waiting_admission_starts_a_new_window_after_expiry
    skip 'PostgreSQL row lock regression' unless ENV['FACET_TEST_PG_URL']

    with_store do |store, db, clock, url|
      assert_nil store.consume('login', 'client', 2, 10)
      waiting_db = open_database(url)
      assert_nil admit_after_wait(db, waiting_db, clock, url)
      assert_nil store.consume('login', 'client', 2, 10)
      assert_equal 10, store.consume('login', 'client', 2, 10)
    ensure
      waiting_db&.close
    end
  end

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
      insert_expired_rows(db, clock)
      assert_nil store.consume('active', 'client', 1, 10)
      assert_equal 5, db.execute("SELECT count(*) FROM rate_limits WHERE policy = 'old'").first[0].to_i
      assert_equal 10, store.consume('active', 'client', 1, 10)
      assert_equal 0, db.execute("SELECT count(*) FROM rate_limits WHERE policy = 'old'").first[0].to_i
    end
  end

  def test_independent_connections_compete_for_last_permit
    with_store do |store, _db, clock, url|
      assert_nil store.consume('login', 'client', 2, 10)
      other_db = open_database(url)
      other = Facet::RateLimit::SQLStore.new(other_db, clock: -> { clock[0] })
      assert_equal [nil, 10], competing_results(store, other)
    ensure
      other_db&.close
    end
  end

  def test_pruning_does_not_delete_a_concurrently_refreshed_row
    skip 'PostgreSQL MVCC regression' unless ENV['FACET_TEST_PG_URL']

    with_store do |store, db, clock, url|
      insert_expired_row(db, clock)
      pruning_db = open_database(url)
      pruning_store = Facet::RateLimit::SQLStore.new(pruning_db, clock: -> { clock[0] })
      assert_nil refresh_while_pruning(db, pruning_db, pruning_store, clock, url).value
      assert_equal 10, store.consume('old', 'key', 1, 10)
    ensure
      pruning_db&.close
    end
  end
end
