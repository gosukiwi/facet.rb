module HealthRoute
  def self.get(_request)
    Response.text(ENV.fetch("FACET_ORIGIN", "unset") + Facet.path("/auth/google/callback"))
  end
end
