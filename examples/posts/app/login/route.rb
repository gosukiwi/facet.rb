# frozen_string_literal: true

require 'digest'
require 'facet/rate_limit'

# Authenticates authors and starts sessions.
module LoginRoute
  SETTINGS = { middleware: { limit_login: :post } }.freeze
  LOGIN_LIMIT = Facet::RateLimit.new('posts.login', limit: 5, window: 60, key: lambda { |request|
    Digest::SHA256.hexdigest(AccountOperations.normalize_email(request.form.fetch('email', '')))
  })

  def self.limit_login(request)
    LOGIN_LIMIT.call(request)
  end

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
