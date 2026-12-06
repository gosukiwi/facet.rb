# frozen_string_literal: true

# Rejects anonymous post writes before dispatching their handlers.
module RequireSignIn
  def self.call(request, json:)
    return nil if request.session.fetch('author_id', 0).positive?

    error = request.params.key?('id') ? 'Sign in to change a post.' : 'Sign in to create a draft.'
    response = json ? Response.json({ 'error' => error }, 401) : Response.text(error, 401)
    response.no_store
  end
end
