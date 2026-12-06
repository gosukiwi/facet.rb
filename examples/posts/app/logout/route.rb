module LogoutRoute
  def self.post(request)
    request.session.destroy
    Response.redirect('/account')
  end
end
