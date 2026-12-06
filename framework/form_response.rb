# frozen_string_literal: false

module Facet
  # Returns a response appropriate for native and enhanced form submissions.
  module FormResponse
    def self.redirect(request, location)
      response = request.accepts_json? ? Response.json({ 'location' => location }) : Response.redirect(location)
      Response.copy(response, navigation_location: location)
    end

    def self.invalid(request, errors:)
      return Response.json({ 'errors' => errors }, 422) if request.accepts_json?

      Response.html(yield, 422)
    end
  end
end
