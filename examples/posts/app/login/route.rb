# frozen_string_literal: false

# Authenticates authors and starts sessions.
module LoginRoute
  def self.post(request)
    email = request.form.fetch('email', '')
    result = request.operations.accounts.login(email, request.form.fetch('password', ''))
    if result.error.empty?
      request.session.regenerate
      request.session['author_id'] = result.author_id
      return Response.redirect('/account')
    end

    Response.html(
      RootLayout.render(AccountForm.render('/login', 'Sign in', 'current-password', email, result.error), request), 422
    )
  end
end
