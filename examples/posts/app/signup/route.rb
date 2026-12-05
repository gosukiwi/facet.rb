module SignupRoute
  def self.post(operations, _params, form, request)
    email = form.fetch("email", "")
    result = operations.accounts.signup(email, form.fetch("password", ""))
    if result.error.empty?
      request.session.regenerate
      request.session["author_id"] = result.author_id
      return Response.redirect("/account")
    end

    Response.html(RootLayout.render(AccountForm.render("/signup", "Create account", "new-password", email, result.error)), 422)
  end
end
