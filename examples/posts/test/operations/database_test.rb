# frozen_string_literal: false

require 'tmpdir'
require 'facet/database'

def open_posts_database(path)
  values = { 'FACET_DATABASE' => path }
  synchronous = ENV['POSTS_SQLITE_SYNCHRONOUS']
  values['POSTS_SQLITE_SYNCHRONOUS'] = synchronous if synchronous
  Facet::Database.from_env(environment: Facet::Environment.new(values),
                           sqlite_synchronous_key: 'POSTS_SQLITE_SYNCHRONOUS')
end

if ARGV.first == '--open-sqlite'
  puts 'ready'
  $stdout.flush
  begin
    database = open_posts_database(ARGV[1].to_s)
    assert_equal 'wal', database.get_first_value('PRAGMA journal_mode')
    database.close
    exit 0
  rescue SQLite3::BusyException
    puts 'SQLite3::BusyException'
    exit 1
  end
end

test 'configures SQLite connections using the runtime engine version' do
  ENV.delete('POSTS_SQLITE_SYNCHRONOUS')
  Dir.mktmpdir('posts-sqlite') do |directory|
    database = open_posts_database(File.join(directory, 'posts.sqlite3'))
    wal_supported = SQLite3.libversion >= 3_051_003
    assert_equal wal_supported ? 'wal' : 'delete', database.get_first_value('PRAGMA journal_mode')
    assert_equal 1, database.get_first_value('PRAGMA foreign_keys')
    if wal_supported
      assert_equal 2, database.get_first_value('PRAGMA synchronous')
      assert_equal 1000, database.get_first_value('PRAGMA wal_autocheckpoint')
    end
  ensure
    database&.close
  end
end

test 'allows NORMAL durability and rejects unsupported SQLite settings' do
  Dir.mktmpdir('posts-sqlite') do |directory|
    path = File.join(directory, 'posts.sqlite3')
    ENV['POSTS_SQLITE_SYNCHRONOUS'] = 'NORMAL'
    database = open_posts_database(path)
    assert_equal 1, database.get_first_value('PRAGMA synchronous') if SQLite3.libversion >= 3_051_003
    database.close

    ENV['POSTS_SQLITE_SYNCHRONOUS'] = 'OFF'
    message = begin
      extra_database = open_posts_database(path)
      extra_database.close
      ''
    rescue ArgumentError => e
      e.message
    end
    assert_includes message, 'synchronous must be FULL or NORMAL'
  end
end

test 'keeps in-memory SQLite databases in memory journal mode' do
  ENV.delete('POSTS_SQLITE_SYNCHRONOUS')
  database = open_posts_database(':memory:')
  assert_equal 'memory', database.get_first_value('PRAGMA journal_mode')
ensure
  database&.close
end

def with_previous_sqlite_writer
  Dir.mktmpdir('posts-sqlite') do |directory|
    path = File.join(directory, 'posts.sqlite3')
    existing = SQLite3::Database.new(path)
    begin_previous_write(existing)
    with_sqlite_opener(path) { |pid, ready| yield existing, pid, ready }
  ensure
    existing&.close
  end
end

def begin_previous_write(existing)
  assert_equal 'delete', existing.get_first_value('PRAGMA journal_mode')
  existing.execute('CREATE TABLE old_data (id INTEGER)')
  existing.execute('BEGIN IMMEDIATE')
end

def with_sqlite_opener(path)
  ready, signal = IO.pipe
  pid = Process.spawn([$PROGRAM_NAME, $PROGRAM_NAME], '--open-sqlite', path, out: signal)
  signal.close
  wait_for_sqlite_opener_start(ready)
  yield pid, ready
ensure
  stop_sqlite_opener(pid) if pid
  signal.close if signal && !signal.closed?
  ready&.close
end

def wait_for_sqlite_opener_start(ready)
  raise 'SQLite opener did not start' unless IO.select([ready], nil, nil, 5)

  assert_equal "ready\n", ready.gets
end

def stop_sqlite_opener(pid)
  return if Process.waitpid(pid, Process::WNOHANG)

  Process.kill('KILL', pid)
  Process.waitpid(pid)
rescue Errno::ECHILD
  # The test already reaped the child.
end

def wait_for_sqlite_opener(pid)
  deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 8
  loop do
    result = Process.waitpid2(pid, Process::WNOHANG)
    return result[1] if result
    raise 'SQLite opener exceeded its wait budget' if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline

    sleep 0.025
  end
end

if SQLite3.libversion >= 3_051_003
  test 'waits for a previous writer before enabling WAL' do
    with_previous_sqlite_writer do |existing, pid, _ready|
      sleep 0.4
      existing.rollback
      assert_equal true, wait_for_sqlite_opener(pid).success?
    end
  end

  test 'preserves the original journal when a writer outlasts WAL setup' do
    with_previous_sqlite_writer do |existing, pid, ready|
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      assert_equal 1, wait_for_sqlite_opener(pid).exitstatus
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
      assert_equal true, elapsed.between?(4.5, 7.5)
      assert_equal "SQLite3::BusyException\n", ready.gets
      assert_equal 'delete', existing.get_first_value('PRAGMA journal_mode')
    end
  end
end
