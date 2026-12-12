# frozen_string_literal: false

require 'minitest/autorun'
require 'sqlite3'
require 'facet/sqlite'
require 'tmpdir'
require 'fileutils'
require 'timeout'
require_relative '../application'

class SessionStoreTest < Minitest::Test
  def setup
    @db = SQLite3::Database.new(':memory:')
    @db.execute_batch(File.read(File.expand_path('../migrations/002_accounts.up.sql', __dir__)))
    @db.execute("INSERT INTO authors (id, email, salt, password_hash) VALUES (1, 'a', 's', 'p')")
    @db.execute("INSERT INTO sessions VALUES ('old', 1, 100)")
    @db.execute_batch(File.read(File.expand_path('../migrations/004_sessions.up.sql', __dir__)))
    @store = Facet::Session::SQLStore.new(@db)
  end

  def test_delete_value_if_active_compares_and_preserves_other_values_and_expiry
    notice = { 'id' => 'one', 'path' => '/posts/1', 'message' => 'hello' }
    @store.update_if_active('old', { 'notice' => [true, notice] }, 50)
    refute @store.delete_value_if_active('old', 'notice', notice.merge('id' => 'other'), 50)
    refute @store.delete_value_if_active('old', 'notice', notice, 100)
    assert @store.delete_value_if_active('old', 'notice', notice, 50)
    refute @store.delete_value_if_active('old', 'notice', notice, 50)
    assert_equal({ 'data' => { 'author_id' => 1 }, 'expires_at' => 100 }, @store.load('old'))
  end

  def test_migration_preserves_existing_sessions_and_updates_merge_without_revival
    assert_equal({ 'data' => { 'author_id' => 1 }, 'expires_at' => 100 }, @store.load('old'))
    @store.update_if_active('old', { 'a' => [true, 1] }, 50)
    @store.update_if_active('old', { 'b' => [true, 2] }, 50)
    assert_equal({ 'author_id' => 1, 'a' => 1, 'b' => 2 }, @store.load('old')['data'])
  end

  def test_updates_do_not_revive_deleted_or_expired_sessions
    @store.update_if_active('old', { 'a' => [true, 1] }, 50)
    @store.update_if_active('old', { 'b' => [true, 2] }, 50)
    @store.delete('old')
    @store.update_if_active('old', { 'a' => [true, 3] }, 50)
    assert_nil @store.load('old')
    @store.replace(nil, 'expired', {}, 1)
    @store.replace(nil, 'new', { 'a' => 1 }, 100)
    assert_nil @store.load('expired')
    @store.update_if_active('new', { 'a' => [true, 4] }, 100)
    assert_equal 1, @store.load('new')['data']['a']
  end

  def test_replace_rolls_back_when_new_digest_already_exists
    @db.execute('INSERT INTO sessions (token_hash, data, expires_at) VALUES (?, ?, ?)',
                ['target', '{"existing":true}', 9_999_999_999])
    old = @store.load('old')
    target = @store.load('target')

    assert_raises(SQLite3::ConstraintException) do
      @store.replace('old', 'target', { 'replacement' => true }, 9_999_999_999)
    end
    assert_equal old, @store.load('old')
    assert_equal target, @store.load('target')
  end
end

# Creates the schema shared by the concurrent session-store scenarios.
module ConcurrentSessionSchema
  private

  def create_session_table(database)
    database.execute('CREATE TABLE sessions (token_hash TEXT PRIMARY KEY, ' \
                     'data TEXT NOT NULL, expires_at INTEGER NOT NULL)')
  end
end

class SessionStoreWritersTest < Minitest::Test
  include ConcurrentSessionSchema

  def test_normally_opened_sqlite_connection_waits_for_a_competing_writer
    with_facet_sqlite_pair do |guard, writer|
      guard.execute('BEGIN IMMEDIATE')
      update = start_facet_update(writer)
      wait_for_blocked_writer(update, guard)
      assert_equal({ 'data' => { 'author_id' => 1, 'extra' => 2 }, 'expires_at' => 100 },
                   Facet::Session::SQLStore.new(guard).load('old'))
    ensure
      stop_thread(update)
    end
  end

  private

  def with_facet_sqlite_pair
    Dir.mktmpdir do |directory|
      path = File.join(directory, 'sessions.sqlite3')
      guard = Facet::SQLite.open(path)
      writer = Facet::SQLite.open(path)
      create_old_session(guard)
      yield guard, writer
    ensure
      rollback_and_close(guard)
      writer&.close
    end
  end

  def create_old_session(connection)
    create_session_table(connection)
    connection.execute('INSERT INTO sessions VALUES (?, ?, ?)', ['old', '{"author_id":1}', 100])
  end

  def start_facet_update(writer)
    Thread.new do
      Thread.current.report_on_exception = false
      Facet::Session::SQLStore.new(writer).update_if_active('old', { 'extra' => [true, 2] }, 50)
    end
  end

  def rollback_and_close(connection)
    connection&.execute('ROLLBACK') if connection&.transaction_active?
    connection&.close
  end

  def wait_for_blocked_writer(update, guard)
    Timeout.timeout(10) do
      # The writer can only sleep here when SQLite is waiting to retry.
      Thread.pass while (status = update.status) && status != 'sleep'
      update.value unless status
      assert_equal 'sleep', status
      guard.execute('COMMIT')
      update.value
    end
  end

  def stop_thread(thread)
    return unless thread&.alive?

    thread.kill
    thread.join
  end
end

class SessionStoreClaimRaceTest < Minitest::Test
  include ConcurrentSessionSchema

  def setup
    @directory = Dir.mktmpdir
    path = File.join(@directory, 'sessions.sqlite3')
    @writer = SQLite3::Database.new(path)
    @claimant = SQLite3::Database.new(path)
    create_session_table(@writer)
    @old_notice = { 'id' => 'old', 'message' => 'hello' }
    @new_notice = { 'id' => 'new', 'message' => 'hello' }
    prepare_blocked_claim
  end

  def teardown
    @writer&.execute('ROLLBACK') if @writer&.transaction_active?
    stop_claim
    @claimant&.close
    @writer&.close
    FileUtils.remove_entry(@directory) if @directory
  end

  def test_claim_does_not_delete_a_notice_replaced_after_its_read
    @claim = Thread.new do
      Facet::Session::SQLStore.new(@claimant).delete_value_if_active('session', 'notice', @old_notice, 50)
    end
    Timeout.timeout(10) { @waiting.pop }
    replace_notice
    @resume << true
    refute Timeout.timeout(10) { @claim.value }
    assert_equal({ 'data' => { 'notice' => @new_notice, 'other' => 1 }, 'expires_at' => 100 },
                 Facet::Session::SQLStore.new(@writer).load('session'))
  end

  private

  def stop_claim
    @resume << true if @resume
    @claim&.kill if @claim&.alive?
    @claim&.join
  end

  def prepare_blocked_claim
    @writer.execute('INSERT INTO sessions VALUES (?, ?, ?)',
                    ['session', JSON.generate({ 'notice' => @old_notice, 'other' => 1 }), 100])
    @writer.execute('BEGIN IMMEDIATE')
    @waiting = Queue.new
    @resume = Queue.new
    @claimant.busy_handler do |_count|
      @waiting << true
      @resume.pop
      true
    end
  end

  def replace_notice
    @writer.execute('UPDATE sessions SET data = ? WHERE token_hash = ?',
                    [JSON.generate({ 'notice' => @new_notice, 'other' => 1 }), 'session'])
    @writer.execute('COMMIT')
  end
end

class SessionStoreOverlapTest < Minitest::Test
  include ConcurrentSessionSchema

  def setup
    @directory = Dir.mktmpdir
    path = File.join(@directory, 'sessions.sqlite3')
    @guard = SQLite3::Database.new(path)
    create_session_table(@guard)
    @guard.execute('INSERT INTO sessions VALUES (?, ?, ?)', ['old', '{"author_id":1}', 100])
    @writers = Array.new(2) { SQLite3::Database.new(path) }
    @waiting = Queue.new
    @gates = Array.new(2) { Queue.new }
    @threads = []
  end

  def teardown
    @guard.execute('ROLLBACK') if @guard&.transaction_active?
    stop_writers
    close_databases
    FileUtils.remove_entry(@directory) if @directory
  end

  def test_overlapping_updates_merge_independent_keys
    @guard.execute('BEGIN IMMEDIATE')
    start_writers
    blocked = Timeout.timeout(10) { [@waiting.pop, @waiting.pop] }
    assert_equal [0, 1], blocked.sort
    @guard.execute('COMMIT')
    @gates.each { |gate| gate << true }
    Timeout.timeout(10) { @threads.each(&:value) }
    assert_equal({ 'data' => { 'author_id' => 1, 'key0' => 0, 'key1' => 1 }, 'expires_at' => 100 },
                 Facet::Session::SQLStore.new(@guard).load('old'))
  end

  private

  def stop_writers
    @gates&.each { |gate| gate << true }
    @threads&.each { |thread| terminate_thread(thread) }
    @threads&.each(&:join)
  end

  def terminate_thread(thread)
    thread.kill if thread.alive?
  end

  def close_databases
    @writers&.each(&:close)
    @guard&.close
  end

  def start_writers
    @writers.each_with_index do |db, index|
      install_contention_handler(db, index)
      @threads << Thread.new do
        Facet::Session::SQLStore.new(db).update_if_active('old', { "key#{index}" => [true, index] }, 50)
      end
    end
  end

  def install_contention_handler(db, index)
    first_contention = true
    db.busy_handler do |_count|
      if first_contention
        first_contention = false
        wait_for_release(index)
      else
        Thread.pass
      end
      true
    end
  end

  def wait_for_release(index)
    @waiting << index
    @gates[index].pop
  end
end
