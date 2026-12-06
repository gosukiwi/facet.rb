# frozen_string_literal: true

require 'facet'

# Reports application health.
module HealthRoute
  def self.get(_request)
    Response.text('ok')
  end
end
