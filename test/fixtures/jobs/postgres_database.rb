require "facet/postgres"

class JobsTestDatabase
  def self.open(_build, _args)
    Facet::Postgres.open(ENV.fetch("FACET_DATABASE"))
  end
end
