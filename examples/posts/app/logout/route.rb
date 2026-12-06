# frozen_string_literal: true

# Ends the current author session.
module LogoutRoute
  def self.post(request)
    request.session.destroy
    Response.redirect(Facet.path('/account'))
  end
end
