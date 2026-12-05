require "pg"

module Facet
  module PostgresDriver
    CONNECTION_ENVIRONMENT = Mutex.new

    def self.connect(config)
      # libpq reads environment defaults during connect, and ENV is process-wide.
      CONNECTION_ENVIRONMENT.synchronize do
        environment = {}
        begin
          PG::Connection.conndefaults.each do |option|
            name = option[:envvar]
            environment[name] = ENV.delete(name) if name && ENV.key?(name)
          end
          PG.connect(host: config.host, port: config.port, dbname: config.database,
            user: config.user, password: config.password, sslmode: config.sslmode,
            sslrootcert: config.sslrootcert || (config.sslmode == "disable" ? "" : "system"),
            gssencmode: "disable", passfile: File::NULL, sslcertmode: "disable")
        ensure
          environment.each { |name, value| ENV[name] = value }
        end
      end
    end
  end
end
