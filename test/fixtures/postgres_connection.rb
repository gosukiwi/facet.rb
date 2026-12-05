require "facet/postgres"

def leave_transaction(db)
  db.transaction do
    db.execute("INSERT INTO facet_pg_test VALUES (2)")
    return :left
  end
end

def check_postgres_connection(url, tls)
  db = Facet::Postgres.open(url)
  begin
    row = db.get_first_row("SELECT $1::text, $2::int, $3::text, $4::bool", [nil, 7, "", false])
    raise "Incorrect bind result" unless row == [nil, "7", "", "f"]
    raise "Unexpected row" unless db.get_first_row("SELECT 1 WHERE FALSE").nil?

    raise "Missing zero-column rows" unless db.execute("SELECT FROM generate_series(1, 2)") == [[], []]
    raise "Missing first zero-column row" unless db.get_first_row("SELECT FROM generate_series(1, 2)") == []
    begin
      db.execute("SELECT FROM generate_series(1, 2) AS id WHERE 1 / (2 - id) > 0")
      raise "Expected a division error"
    rescue PG::DivisionByZero
      nil
    end
    created = db.execute("CREATE TEMP TABLE facet_pg_no_columns AS SELECT FROM generate_series(1, 2)")
    raise "Command returned rows" unless created == []
    raise "Missing rows from zero-column table" unless db.execute("TABLE facet_pg_no_columns") == [[], []]

    payload = "é" * 40_000
    echoed = db.get_first_row("SELECT $1::text", [payload])
    raise "Incomplete request or response" unless echoed.first.b == payload.b

    ssl = db.get_first_row("SELECT ssl FROM pg_stat_ssl WHERE pid = pg_backend_pid()")
    raise "Incorrect transport" unless ssl == [tls ? "t" : "f"]

    db.execute("CREATE TEMP TABLE facet_pg_test (id int PRIMARY KEY)")
    result = db.transaction do
      db.execute("INSERT INTO facet_pg_test VALUES (1)")
      begin
        db.transaction { raise "Nested block ran" }
      rescue RuntimeError => error
        raise unless error.message == "PostgreSQL transactions cannot be nested"
      end
      :committed
    end
    raise "Transaction lost its return value" unless result == :committed

    begin
      db.transaction do
        db.execute("INSERT INTO facet_pg_test VALUES (2)")
        raise ArgumentError, "roll back"
      end
    rescue ArgumentError => error
      raise unless error.message == "roll back"
    end

    raise "Nonlocal exit failed" unless leave_transaction(db) == :left

    begin
      db.transaction do
        db.execute("INSERT INTO facet_pg_test VALUES (2)")
        begin
          db.execute("INSERT INTO facet_pg_test VALUES (1)")
        rescue StandardError
          :rescued
        end
      end
      raise "Failed transaction returned successfully"
    rescue RuntimeError => error
      raise unless error.message == "PostgreSQL transaction was aborted"
    end

    raise "Incorrect rows after transactions" unless db.execute("SELECT id FROM facet_pg_test ORDER BY id") == [["1"]]
  ensure
    db.close
  end
end

check_postgres_connection(ENV["FACET_TEST_PG_PEM_URL"] || ENV.fetch("FACET_TEST_PG_TLS_URL"), true)

plain_url = ENV["FACET_TEST_PG_PLAIN_URL"]
check_postgres_connection(plain_url, false) if plain_url

["FACET_TEST_PG_WRONG_CA_URL", "FACET_TEST_PG_WRONG_HOST_URL", "FACET_TEST_PG_NO_TLS_URL", "FACET_TEST_PG_DER_URL", "FACET_TEST_PG_TRUSTED_PEM_URL"].each do |name|
  url = ENV[name]
  if url
    begin
      db = Facet::Postgres.open(url)
      db.close
      raise "Startup accepted #{name}"
    rescue RuntimeError => error
      raise unless error.message == "Cannot open the configured PostgreSQL database"
    end
  end
end

puts "PostgreSQL connection verified"
