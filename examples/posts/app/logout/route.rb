# frozen_string_literal: true

# Ends the current author session.
module LogoutRoute
  def self.post(request)
    request.session.destroy
    Response.redirect('/account')
  end
end
