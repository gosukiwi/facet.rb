module Facet
  module FormResponse
    def self.redirect(request, location)
      request.accepts_json? ? Response.json({"location" => location}) : Response.redirect(location)
    end

    def self.invalid(request, errors:)
      return Response.json({"errors" => errors}, 422) if request.accepts_json?

      Response.html(yield, 422)
    end
  end
end
