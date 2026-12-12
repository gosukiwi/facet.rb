require "minitest/autorun"
require "sqlite3"
require "tmpdir"

class JobsStoreTest < Minitest::Test
  class InterleavedConnection
    def initialize(database, &other_worker)
      @database = database
      @other_worker = other_worker
    end

    def execute(sql, parameters)
      rows = @database.execute(sql, parameters)
      if @other_worker && !rows.empty?
        other_worker = @other_worker
        @other_worker = nil
        other_worker.call
      end
      rows
    end
  end

  def setup
    require_relative "../framework/facet/jobs/store"
    @directory = Dir.mktmpdir("facet-jobs")
    @path = File.join(@directory, "jobs.sqlite3")
    @database = SQLite3::Database.new(@path)
    @database.execute_batch(File.read(File.expand_path("../framework/facet/jobs/schema/sqlite.up.sql", __dir__)))
    @store = Facet::Jobs::Store.new(@database)
  end

  def teardown
    @database&.close
    FileUtils.remove_entry(@directory) if @directory
  end

  def test_enqueue_uses_the_callers_transaction
    @database.execute("CREATE TABLE posts (body TEXT)")
    @database.execute("BEGIN")
    @database.execute("INSERT INTO posts VALUES ('hello')")
    enqueue
    @database.execute("ROLLBACK")

    assert_empty @database.execute("SELECT * FROM posts")
    assert_empty @database.execute("SELECT * FROM facet_jobs")

    @database.execute("BEGIN")
    @database.execute("INSERT INTO posts VALUES ('hello')")
    id = enqueue
    @database.execute("COMMIT")

    assert_kind_of Integer, id
    assert_equal [["hello"]], @database.execute("SELECT * FROM posts")
    assert_equal [[id, "deliver", '["A"]', 100, 100]], @database.execute("SELECT id, name, arguments_json, enqueued_at, available_at FROM facet_jobs")
  end

  def test_claims_order_by_availability_then_id_and_an_idle_poll_can_read_only
    future = enqueue(at: 400)
    first = enqueue(at: 300)
    second = enqueue(at: 300)
    earliest = enqueue(at: 200)

    assert_equal earliest, @store.claim(now: 300, lease_ms: 50).id
    claim = @store.claim(now: 300, lease_ms: 50)
    assert_equal [first, "deliver", '["A"]', 1], [claim.id, claim.name, claim.arguments_json, claim.attempt]
    following = @store.claim(now: 300, lease_ms: 50)
    assert_equal second, following.id
    refute_equal claim.token, following.token

    @database.execute("PRAGMA query_only = ON")
    assert_nil @store.claim(now: 349, lease_ms: 50)
    @database.execute("PRAGMA query_only = OFF")
    assert_equal future, @store.claim(now: 400, lease_ms: 50).id
  end

  def test_renew_and_success_require_a_live_lease_and_clear_payload
    id = enqueue
    claim = @store.claim(now: 100, lease_ms: 50)

    assert @store.renew(claim, now: 120, lease_ms: 50)
    assert_nil @store.claim(now: 150, lease_ms: 50)
    refute @store.renew(claim, now: 170, lease_ms: 50)
    refute @store.succeed(claim, now: 170)
    assert_equal [["running"]], @database.execute("SELECT status FROM facet_jobs WHERE id = $1", [id])

    other_id = enqueue
    other = @store.claim(now: 180, lease_ms: 50)
    assert_equal other_id, other.id
    assert @store.succeed(other, now: 200)
    refute @store.succeed(other, now: 201)
    assert_equal [["succeeded", 200, nil, nil, nil]], @database.execute(
      "SELECT status, finished_at, arguments_json, token, lease_expires_at FROM facet_jobs WHERE id = $1", [other_id]
    )
  end

  def test_failure_retries_at_the_four_delays_and_discards_the_payload_on_attempt_five
    id = enqueue
    now = 100
    [10_000, 20_000, 40_000, 80_000].each_with_index do |delay, index|
      claim = @store.claim(now: now, lease_ms: 1_000)
      assert_equal [id, index + 1], [claim.id, claim.attempt]
      assert @store.fail(claim, "temporary", now: now + 1)
      now += delay + 1
      assert_nil @store.claim(now: now - 1, lease_ms: 1_000)
    end
    claim = @store.claim(now: now, lease_ms: 1_000)
    assert_equal [id, 5], [claim.id, claim.attempt]
    message = "cannot\nretry\r\t\e\0: " + "🙂" * 300
    assert @store.fail(claim, message, now: now + 1)
    assert_nil @store.claim(now: now + 100_000, lease_ms: 1_000)

    status, summary, arguments = @database.execute("SELECT status, last_error, arguments_json FROM facet_jobs").first
    assert_equal "failed", status
    assert_nil arguments
    assert_match(/\Acannot retry    : /, summary)
    assert_operator summary.bytesize, :<=, 512
    assert_predicate summary, :valid_encoding?
  end

  def test_expired_claims_retry_from_lease_deadline_and_old_tokens_cannot_mutate
    id = enqueue
    old = @store.claim(now: 100, lease_ms: 50)
    refute @store.fail(old, "late", now: 150)

    assert_nil @store.claim(now: 10_149, lease_ms: 50)
    claim = @store.claim(now: 10_150, lease_ms: 50)
    assert_equal [id, 2], [claim.id, claim.attempt]
    refute_equal old.token, claim.token
    refute @store.renew(old, now: 10_151, lease_ms: 50)
    refute @store.succeed(old, now: 10_151)
    refute @store.fail(old, "stale", now: 10_151, terminal: true)

    # Skip each expiry poll until its retry is already due.
    [30_200, 70_250, 150_300].each do |now|
      claim = @store.claim(now: now, lease_ms: 50)
      assert_equal id, claim.id
    end
    assert_equal 5, claim.attempt
    assert_nil @store.claim(now: 150_900, lease_ms: 50)
    assert_equal [["failed", 150_350, "Job lease expired", nil]], @database.execute(
      "SELECT status, finished_at, last_error, arguments_json FROM facet_jobs"
    )
  end

  def test_history_filters_terminal_summaries_and_preserves_the_latest_error
    completed = enqueue
    claim = @store.claim(now: 100, lease_ms: 50)
    assert @store.fail(claim, "first failure", now: 110)
    claim = @store.claim(now: 10_110, lease_ms: 50)
    assert @store.succeed(claim, now: 10_120)
    failed = enqueue
    claim = @store.claim(now: 10_120, lease_ms: 50)
    assert @store.fail(claim, "bad input", now: 10_120, terminal: true)
    enqueue

    failure = {"id" => failed, "name" => "deliver", "status" => "failed", "attempt" => 1,
               "enqueued_at" => 100, "finished_at" => 10_120, "last_error" => "bad input"}
    success = {"id" => completed, "name" => "deliver", "status" => "succeeded", "attempt" => 2,
               "enqueued_at" => 100, "finished_at" => 10_120, "last_error" => "first failure"}
    assert_equal [failure, success], @store.list(failed_only: false, limit: 10)
    assert_equal [failure], @store.list(failed_only: false, limit: 1)
    assert_equal [failure], @store.list(failed_only: true, limit: 10)
  end

  def test_prune_uses_separate_cutoffs_and_a_total_batch_limit
    old_success = enqueue(at: 100)
    assert @store.succeed(@store.claim(now: 100, lease_ms: 50), now: 100)
    old_failure = enqueue(at: 300)
    assert @store.fail(@store.claim(now: 300, lease_ms: 50), "bad input", now: 300, terminal: true)
    recent_failure = enqueue(at: 550)
    assert @store.fail(@store.claim(now: 550, lease_ms: 50), "bad input", now: 550, terminal: true)
    at_success_cutoff = enqueue(at: 600)
    assert @store.succeed(@store.claim(now: 600, lease_ms: 50), now: 600)
    running = enqueue(at: 650)
    assert_equal running, @store.claim(now: 650, lease_ms: 1_000).id
    queued = enqueue(at: 2_000)

    assert_equal 1, @store.prune(now: 1_000, succeeded_ms: 400, failed_ms: 500, batch_size: 1)
    assert_equal [old_failure, recent_failure, at_success_cutoff, running, queued],
      @database.execute("SELECT id FROM facet_jobs ORDER BY id").flatten
    assert_equal 1, @store.prune(now: 1_000, succeeded_ms: 400, failed_ms: 500, batch_size: 1)
    assert_equal 0, @store.prune(now: 1_000, succeeded_ms: 400, failed_ms: 500, batch_size: 1)
    assert_equal [recent_failure, at_success_cutoff, running, queued],
      @database.execute("SELECT id FROM facet_jobs ORDER BY id").flatten
    refute_includes @store.list(failed_only: false, limit: 10).map { |row| row.fetch("id") }, old_success
  end

  def test_a_worker_rescans_if_another_worker_claims_its_candidate
    first = enqueue
    second = enqueue

    SQLite3::Database.new(@path) do |other_database|
      other_store = Facet::Jobs::Store.new(other_database)
      interleaved = InterleavedConnection.new(@database) do
        assert_equal first, other_store.claim(now: 100, lease_ms: 50).id
      end
      claim = Facet::Jobs::Store.new(interleaved).claim(now: 100, lease_ms: 50)
      assert_equal [second, 1], [claim.id, claim.attempt]
    end
    assert_nil @store.claim(now: 100, lease_ms: 50)
  end

  def test_recovery_keeps_a_lease_that_another_worker_renewed
    id = enqueue
    claim = @store.claim(now: 100, lease_ms: 50)

    SQLite3::Database.new(@path) do |other_database|
      other_store = Facet::Jobs::Store.new(other_database)
      interleaved = InterleavedConnection.new(@database) do
        assert other_store.renew(claim, now: 149, lease_ms: 50)
      end
      assert_nil Facet::Jobs::Store.new(interleaved).claim(now: 150, lease_ms: 50)
    end

    assert @store.succeed(claim, now: 198)
    assert_equal [[id, "succeeded", 1]], @database.execute("SELECT id, status, attempt FROM facet_jobs")
  end

  private

  def enqueue(at: 100)
    @store.enqueue("deliver", '["A"]', now: 100, available_at: at)
  end
end
