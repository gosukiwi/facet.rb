require 'sqlite3'

module Facet
  module SQLite
    def self.open(path, busy_timeout: 100, synchronous: 'FULL')
      synchronous = case synchronous
                    when 'FULL' then 'PRAGMA synchronous = FULL'
                    when 'NORMAL' then 'PRAGMA synchronous = NORMAL'
                    else raise ArgumentError, 'SQLite synchronous must be FULL or NORMAL'
                    end

      db = SQLite3::Database.new(path)
      begin
        db.busy_handler_timeout = busy_timeout
        db.execute('PRAGMA foreign_keys = ON')
        configure_wal(db, synchronous) if SQLite3.libversion >= 3_051_003
        db
      rescue StandardError
        db.close
        raise
      end
    end

    def self.configure_wal(db, synchronous)
      return unless enable_wal(db)

      db.execute('PRAGMA wal_autocheckpoint = 1000')
      db.execute(synchronous)
    end

    def self.enable_wal(db)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5
      begin
        journal_mode = db.get_first_value('PRAGMA journal_mode')
        return false if journal_mode == 'memory'
        return true if journal_mode == 'wal' || db.get_first_value('PRAGMA journal_mode = WAL') == 'wal'

        raise 'Could not enable SQLite WAL mode'
      rescue SQLite3::BusyException
        # SQLite can skip its busy handler when changing journal mode.
        raise if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline

        sleep 0.025
        retry
      end
    end
  end
end
