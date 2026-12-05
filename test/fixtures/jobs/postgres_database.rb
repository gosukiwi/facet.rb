require "pg"

class JobsTestDatabase
  def self.open(_build, _args)
    connection = PG.connect(ENV.fetch("TEST_PG_HOST"), ENV.fetch("TEST_PG_PORT").to_i,
                            ENV.fetch("TEST_PG_DATABASE"), ENV.fetch("TEST_PG_USER"), ENV.fetch("TEST_PG_PASSWORD"))
    connection.exec("SET search_path TO " + ENV.fetch("TEST_PG_SCHEMA"))
    new(connection)
  end

  def initialize(connection)
    @connection = connection
  end

  def execute(sql, parameters)
    result = @connection.exec_params(sql, parameters.map { |value| value.to_s })
    rows = []
    result.ntuples.times do |i|
      row = []
      result.nfields.times { |j| row << result.getvalue(i, j).to_s }
      rows << row
    end
    rows
  end
end
