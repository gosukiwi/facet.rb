require "facet/sqlite"

module JobsTestDatabase
  def self.open(_build, _args)
    Facet::SQLite.open(ENV.fetch("FACET_DATABASE"))
  end
end
