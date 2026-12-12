# frozen_string_literal: true

require_relative 'postgres_config'

if RUBY_ENGINE == 'spinel'
  require_relative 'postgres_spinel'
else
  require_relative 'postgres_libpq'
end

module Facet
  # Executes PostgreSQL queries and transactions through the active Ruby driver.
  class Postgres
    def self.open(url, env: Environment.new)
      config = PostgresConfig.parse(url)
      begin
        new(PostgresDriver.connect(config, env: env))
      rescue PostgresConfig::AmbientServiceError
        raise
      rescue StandardError
        raise RuntimeError, 'Cannot open the configured PostgreSQL database', cause: nil
      end
    end

    def initialize(connection)
      @connection = connection
      @in_transaction = false
    end

    def execute(sql, params = [])
      result = @connection.exec_params(sql, params.map { |value| value&.to_s })
      column_count = result.nfields
      rows = []
      PostgresDriver.row_count(@connection, result).times do |i|
        row = []
        column_count.times { |j| row << result.getvalue(i, j) }
        rows << row
      end
      rows
    end

    def execute_batch(sql)
      @connection.exec(sql)
      nil
    end

    def transaction
      begin_transaction
      begin
        result = yield
        commit_transaction
        result
      ensure
        reset_transaction
      end
    end

    def close
      @connection.close
    end

    private

    def begin_transaction
      if @in_transaction || @connection.transaction_status != PG::PQTRANS_IDLE
        raise 'PostgreSQL transactions cannot be nested'
      end

      @connection.exec('BEGIN')
      @in_transaction = true
    end

    def commit_transaction
      # PostgreSQL reports COMMIT on a failed transaction as a successful ROLLBACK.
      raise 'PostgreSQL transaction was aborted' unless @connection.transaction_status == PG::PQTRANS_INTRANS

      @connection.exec('COMMIT')
    end

    def reset_transaction
      status = @connection.transaction_status
      @connection.exec('ROLLBACK') if [PG::PQTRANS_INTRANS, PG::PQTRANS_INERROR].include?(status)
    rescue StandardError
      # Preserve the original error or nonlocal exit if the connection is lost.
    ensure
      @in_transaction = false
    end
  end
end
