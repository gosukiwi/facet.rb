module Facet
  module DevVersion
    PATH = "/__facet/version".freeze

    def self.path(base_path)
      base_path == "/" ? PATH : base_path + PATH
    end
  end
end
