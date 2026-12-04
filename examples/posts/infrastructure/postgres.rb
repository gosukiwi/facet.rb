require "uri"

module Infrastructure
  class Postgres
    def self.open(url)
      require "pg"
      uri = URI.parse(url)
      raise "Invalid PostgreSQL database URL" if uri.host.to_s.empty? || uri.path.to_s.length < 2 || uri.user.to_s.empty? || uri.query || uri.fragment
      port = uri.port.to_i
      connection = if RUBY_ENGINE == "spinel"
        PG.connect(uri.host.to_s, port == 0 ? 5432 : port,
                   URI.decode_uri_component(uri.path.delete_prefix("/")),
                   URI.decode_uri_component(uri.user.to_s), URI.decode_uri_component(uri.password.to_s))
      else
        PG.connect(url)
      end
      Postgres.new(connection)
    rescue StandardError
      raise "Cannot open the configured PostgreSQL database"
    end

    def initialize(connection)
      @connection = connection
    end

    def execute(sql, parameters = [])
      result = @connection.exec_params(sql, parameters.map { |value| value.to_s })
      rows = []
      result.ntuples.times do |i|
        row = []
        result.nfields.times { |j| row << result.getvalue(i, j).to_s }
        rows << row
      end
      rows
    end

    def get_first_row(sql, parameters = [])
      execute(sql, parameters).first
    end

    def transaction
      @connection.exec("BEGIN")
      begin
        yield
        @connection.exec("COMMIT")
      rescue StandardError
        @connection.exec("ROLLBACK")
        raise
      end
    end
  end
end
