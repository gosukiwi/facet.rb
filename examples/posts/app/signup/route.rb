# frozen_string_literal: false

# Registers authors and starts sessions.
module SignupRoute
  def self.post(request)
    email = request.form.fetch('email', '')
    result = request.operations.accounts.signup(email, request.form.fetch('password', ''))
    if result.error.empty?
      request.session.regenerate
      request.session['author_id'] = result.author_id
      return Response.redirect('/account')
    end

    Response.html(
      RootLayout.render(AccountForm.render('/signup', 'Create account', 'new-password', email, result.error),
                        request), 422
    )
  end
end
