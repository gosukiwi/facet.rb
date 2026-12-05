require_relative "postgres_config"

if RUBY_ENGINE == "spinel"
  require_relative "postgres_spinel"
else
  require_relative "postgres_libpq"
end

module Facet
  class Postgres
    def self.open(url)
      config = PostgresConfig.parse(url)
      PostgresDriver.check_environment unless RUBY_ENGINE == "spinel"
      begin
        new(PostgresDriver.connect(config))
      rescue StandardError
        raise RuntimeError, "Cannot open the configured PostgreSQL database", cause: nil
      end
    end

    def initialize(connection)
      @connection = connection
      @in_transaction = false
    end

    def execute(sql, params = [])
      result = @connection.exec_params(sql, params.map { |value| value.nil? ? nil : value.to_s })
      column_count = result.nfields
      row_count = if RUBY_ENGINE == "spinel" && column_count == 0
        @connection.empty_row_count
      else
        result.ntuples
      end
      rows = []
      row_count.times do |i|
        row = []
        column_count.times { |j| row << result.getvalue(i, j) }
        rows << row
      end
      rows
    end

    def get_first_row(sql, params = [])
      execute(sql, params).first
    end

    def transaction
      if @in_transaction || @connection.transaction_status != PG::PQTRANS_IDLE
        raise "PostgreSQL transactions cannot be nested"
      end

      @connection.exec("BEGIN")
      @in_transaction = true
      committed = false
      begin
        result = yield
        # PostgreSQL reports COMMIT on a failed transaction as a successful ROLLBACK.
        unless @connection.transaction_status == PG::PQTRANS_INTRANS
          raise "PostgreSQL transaction was aborted"
        end
        @connection.exec("COMMIT")
        committed = true
        result
      ensure
        begin
          unless committed
            status = @connection.transaction_status
            @connection.exec("ROLLBACK") if status == PG::PQTRANS_INTRANS || status == PG::PQTRANS_INERROR
          end
        rescue StandardError
          # Preserve the original error or nonlocal exit if the connection is lost.
        ensure
          @in_transaction = false
        end
      end
    end

    def close
      @connection.close
    end
  end
end
