require "pg"
require_relative "facet/postgres_config"

module Facet
  module PostgresMigrate
    def self.run(url, migrations)
      config = PostgresConfig.parse(url)
      environment = {}
      PG::Connection.conndefaults.each do |option|
        name = option[:envvar]
        environment[name] = ENV.delete(name) if name && ENV.key?(name)
      end
      begin
        db = PG.connect(host: config.host, port: config.port, dbname: config.database,
        user: config.user, password: config.password, sslmode: config.sslmode,
        sslrootcert: config.sslrootcert || (config.sslmode == "disable" ? "" : "system"),
        gssencmode: "disable", passfile: File::NULL, sslcertmode: "disable")
      ensure
        environment.each { |name, value| ENV[name] = value }
      end
      begin
        migrations.each do |version, path|
          override = File.join(File.dirname(path), "postgresql", File.basename(path))
          migration = File.file?(override) ? override : path
          db.transaction do |tx|
            tx.exec("SELECT pg_advisory_xact_lock(92165821)")
            tx.exec("CREATE TABLE IF NOT EXISTS facet_schema_migrations (version TEXT PRIMARY KEY NOT NULL)")
            next unless tx.exec_params("SELECT 1 FROM facet_schema_migrations WHERE version = $1", [version]).ntuples.zero?

            # A DO block within a transaction forbids migration-level COMMIT/ROLLBACK.
            body = "BEGIN\n#{File.read(migration)}\nEND"
            tx.exec("DO #{tx.escape_literal(body)}")
            tx.exec_params("INSERT INTO facet_schema_migrations (version) VALUES ($1)", [version])
          end
        rescue PG::Error => error
          raise "#{File.basename(path)}: PostgreSQL migration failed (#{error.result&.error_field(PG::PG_DIAG_SQLSTATE)})"
        end
      ensure
        db.close
      end
    end
  end
end
