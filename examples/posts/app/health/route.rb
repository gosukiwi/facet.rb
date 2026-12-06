require 'facet'

module HealthRoute
  def self.get(_request)
    Response.text('ok')
  end
end
