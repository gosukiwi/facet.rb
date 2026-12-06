# frozen_string_literal: true

# Authenticates authors and starts sessions.
module LoginRoute
  def self.post(request)
    form = request.form
    email = form.fetch('email', '')
    result = request.operations.accounts.login(email, form.fetch('password', ''))
    return invalid_credentials(request, email, result.error) unless result.error.empty?

    session = request.session
    session.regenerate
    session['author_id'] = result.author_id
    Response.redirect(Facet.path('/account'))
  end

  def self.invalid_credentials(request, email, error)
    form = AccountForm.render(
      action: Facet.path('/login'), label: 'Sign in', autocomplete: 'current-password', email: email, error: error
    )
    Response.html(RootLayout.render(form, request), 422)
  end
  private_class_method :invalid_credentials
end
