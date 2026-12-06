# frozen_string_literal: true

# Carries an enhanced request response back to the submitting component.
class FacetFormResponse
  attr_reader :status, :body, :location

  def initialize(status, body)
    @status = status
    @body = body
    @location = +''
  end

  def navigate(path)
    @location = path
  end
end
