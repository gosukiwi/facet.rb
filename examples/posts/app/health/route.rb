# frozen_string_literal: false

require 'facet'

# Reports application health.
module HealthRoute
  def self.get(_request)
    Response.text('ok')
  end
end
