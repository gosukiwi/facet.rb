# frozen_string_literal: true

# Registers authors and starts sessions.
module SignupRoute
  def self.post(request)
    form = request.form
    email = form.fetch('email', '')
    result = request.operations.accounts.signup(email, form.fetch('password', ''))
    return invalid_signup(request, email, result.error) unless result.error.empty?

    session = request.session
    session.regenerate
    session['author_id'] = result.author_id
    Response.redirect('/account')
  end

  def self.invalid_signup(request, email, error)
    form = AccountForm.render(
      action: '/signup', label: 'Create account', autocomplete: 'new-password', email: email, error: error
    )
    Response.html(RootLayout.render(form, request), 422)
  end
  private_class_method :invalid_signup
end
