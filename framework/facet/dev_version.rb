# frozen_string_literal: true

module Facet
  # Identifies the build version served to development browsers.
  module DevVersion
    PATH = '/__facet/version'

    def self.path(base_path)
      base_path == '/' ? PATH : base_path + PATH
    end
  end
end
