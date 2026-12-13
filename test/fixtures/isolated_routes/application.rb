require "sqlite3"

Application = Facet::Application.new(database: ->(_build, _args) {
  SQLite3::Database.new(ENV.fetch("FACET_DATABASE"))
}, operations: ->(services) { services.database })
