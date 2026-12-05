require "facet"

module HealthRoute
  def self.get(_operations, _params)
    Response.text("ok")
  end
end
