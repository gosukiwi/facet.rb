require "facet/database"

raise "unset database was not optional" unless Facet::Database.from_env(environment: Facet::Environment.new({})).nil?
environment = Facet::Environment.new({"FACET_DATABASE" => ":memory:", "APP_SYNC" => "NORMAL"})
database = Facet::Database.from_env(environment: environment, sqlite_synchronous_key: "APP_SYNC")
raise "incorrect database" unless database.get_first_value("PRAGMA journal_mode") == "memory"
database.close
begin
  Facet::Database.from_env(environment: Facet::Environment.new({"FACET_DATABASE" => "postgresql://invalid"}))
  raise "invalid PostgreSQL URL was accepted"
rescue ArgumentError => error
  raise unless error.message == "Invalid PostgreSQL connection URL"
end
puts "database factory works"
