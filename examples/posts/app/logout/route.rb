module LogoutRoute
  def self.post(operations, _params, _form, request)
    operations.accounts.logout(request.cookie("session"))
    SessionCookie.redirect("", 0)
  end
end
