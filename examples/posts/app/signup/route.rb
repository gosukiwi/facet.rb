module SignupRoute
  def self.post(operations, _params, form, request)
    email = form.fetch("email", "")
    result = operations.accounts.signup(email, form.fetch("password", ""), request.cookie("session"))
    return SessionCookie.redirect(result.token, AccountOperations::SESSION_LIFETIME) if result.error.empty?

    Response.html(RootLayout.render(AccountForm.render("/signup", "Create account", "new-password", email, result.error)), 422)
  end
end
