require "facet/database"

raise "unset database was not optional" unless Facet::Database.from_env(environment: Facet::Environment.new({})).nil?
environment = Facet::Environment.new({"FACET_DATABASE" => ":memory:", "FACET_SQLITE_SYNCHRONOUS" => "NORMAL"})
database = Facet::Database.from_env(environment: environment)
raise "incorrect database" unless database.get_first_value("PRAGMA journal_mode") == "memory"
database.close
begin
  Facet::Database.from_env(environment: Facet::Environment.new({"FACET_DATABASE" => "postgresql://invalid"}))
  raise "invalid PostgreSQL URL was accepted"
rescue ArgumentError => error
  raise unless error.message == "Invalid PostgreSQL connection URL"
end
puts "database factory works"
