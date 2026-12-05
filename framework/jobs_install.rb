require_relative "schema_install"

module Facet
  class JobsInstall < SchemaInstall
    def initialize(app)
      super(app, :jobs)
    end
  end
end
