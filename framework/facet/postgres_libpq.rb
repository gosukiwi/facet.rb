# frozen_string_literal: true

require 'pg'
require_relative 'environment'
require_relative 'postgres_config'

module Facet
  # Adapts the installed PostgreSQL client to the framework database interface.
  module PostgresDriver
    # Explicit options take precedence over environment defaults in libpq.
    DEFAULTS = PG::Connection.conninfo_parse('').each_with_object({}) do |option, defaults|
      name = option.fetch(:keyword)
      next unless option[:envvar] && name != 'service'

      defaults[name.to_sym] = case name
                              when 'min_protocol_version', 'max_protocol_version' then '3.0'
                              when 'require_auth' then 'none,password,md5,scram-sha-256,gss,sspi'
                              else option[:compiled] || ''
                              end
    end.freeze

    def self.connect(config, env: Environment.new)
      # libpq has no connection option that disables looking up an ambient service.
      if env.key?('PGSERVICE')
        raise PostgresConfig::AmbientServiceError, 'Unset PGSERVICE to use a Facet PostgreSQL URL', cause: nil
      end

      config.root_certificate_pem
      PG.connect(**DEFAULTS.merge(host: config.host, port: config.port, dbname: config.database,
                                  user: config.user, password: config.password.to_s, sslmode: config.sslmode,
                                  sslrootcert: config.sslrootcert || (config.sslmode == 'disable' ? '' : 'system'),
                                  gssencmode: 'disable', passfile: File::NULL, sslcertmode: 'disable'))
    end

    def self.row_count(_connection, result)
      result.ntuples
    end
  end
end
