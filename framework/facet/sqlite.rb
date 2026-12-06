# frozen_string_literal: false

require 'sqlite3'

module Facet
  # Opens and configures SQLite databases for application use.
  module SQLite
    def self.open(path, busy_timeout: 100, synchronous: 'FULL')
      pragma = synchronous_pragma(synchronous)
      db = SQLite3::Database.new(path)
      db.busy_handler_timeout = busy_timeout
      db.execute('PRAGMA foreign_keys = ON')
      configure_wal(db, pragma) if SQLite3.libversion >= 3_051_003
      db
    rescue StandardError
      db&.close
      raise
    end

    def self.synchronous_pragma(mode)
      case mode
      when 'FULL' then 'PRAGMA synchronous = FULL'
      when 'NORMAL' then 'PRAGMA synchronous = NORMAL'
      else raise ArgumentError, 'SQLite synchronous must be FULL or NORMAL'
      end
    end
    private_class_method :synchronous_pragma

    def self.configure_wal(db, synchronous)
      return unless enable_wal(db)

      db.execute('PRAGMA wal_autocheckpoint = 1000')
      db.execute(synchronous)
    end

    def self.enable_wal(db)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5
      begin
        switch_journal_mode(db)
      rescue SQLite3::BusyException
        # SQLite can skip its busy handler when changing journal mode.
        raise if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline

        sleep 0.025
        retry
      end
    end

    def self.switch_journal_mode(db)
      journal_mode = db.get_first_value('PRAGMA journal_mode')
      return false if journal_mode == 'memory'
      return true if journal_mode == 'wal' || db.get_first_value('PRAGMA journal_mode = WAL') == 'wal'

      raise 'Could not enable SQLite WAL mode'
    end
    private_class_method :switch_journal_mode
  end
end
