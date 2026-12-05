require "facet/cache/sql"
require "facet/sqlite"
require "facet/postgres"

dialect = ENV.fetch("FACET_CACHE_DIALECT")
location = ENV.fetch("FACET_DATABASE")
db = dialect == "sqlite" ? Facet::SQLite.open(location) : Facet::Postgres.open(location)

begin
  phase = ARGV.fetch(0)
  store = Facet::Cache::SQLStore.new(db, dialect: dialect.to_sym, max_value_bytes: 32)
  key = "é'; DROP TABLE facet_cache_entries; --"
  if phase == "write"
    File.read(ENV.fetch("FACET_CACHE_SCHEMA")).split(";").each do |sql|
      db.execute(sql, []) unless sql.strip.empty?
    end
    raise "Write failed" unless store.write(key, [false, "é\0", nil], expires_in: 60)
    raise "Short write failed" unless store.write("expired", true, expires_in: 0.05)
    raise "Oversize replacement succeeded" if store.write(key, "é" * 16, expires_in: 1)
  else
    raise "Cannot read another process's entry" unless store.read(key) == [false, "é\0", nil]
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5
    while store.read("expired") == true
      raise "Entry did not expire" if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline

      sleep 0.01
    end
    raise "Expired entry looks live" if store.delete("expired")
    raise "Replacement failed" unless store.write(key, false, expires_in: 60)
    raise "Cached false was lost" unless store.read(key) == false
    db.execute("DELETE FROM facet_cache_entries WHERE cache_key = 'expired'", [])
    db.execute("INSERT INTO facet_cache_entries VALUES ('old', 'true', 0)", [])
    raise "Prune missed expired entry" unless store.prune(limit: 1) == 1
    raise "Prune removed live entry" unless store.prune == 0 && store.read(key) == false
    raise "Delete missed live entry" unless store.delete(key) && store.read(key).nil?
  end
ensure
  db.close
end
