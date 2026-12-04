module LoginRoute
  def self.post(operations, _params, form, request)
    email = form.fetch("email", "")
    result = operations.accounts.login(email, form.fetch("password", ""), request.cookie("session"))
    return SessionCookie.redirect(result.token, AccountOperations::SESSION_LIFETIME) if result.error.empty?

    Response.html(RootLayout.render(AccountForm.render("/login", "Sign in", "current-password", email, result.error)), 422)
  end
end
