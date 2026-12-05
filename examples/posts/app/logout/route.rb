module LogoutRoute
  def self.post(operations, _params, _form, request)
    request.session.destroy
    Response.redirect("/account")
  end
end
