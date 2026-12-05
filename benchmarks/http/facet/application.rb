require "sqlite3"

module Application
  def self.operations(_build, args)
    database = SQLite3::Database.new(args.fetch(0))
    database.execute("PRAGMA journal_mode = WAL")
    database.execute("PRAGMA synchronous = FULL")
    database.execute("CREATE TABLE writes (id INTEGER PRIMARY KEY, body TEXT NOT NULL)")
    puts "SQLite #{database.get_first_value("SELECT sqlite_version()")}"
    database.prepare("INSERT INTO writes (body) VALUES (?)")
  end
end
