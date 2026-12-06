# frozen_string_literal: false

# Creates posts from submitted forms.
module PostsFormRoute
  def self.post(request)
    author_id = request.session.fetch('author_id', 0)
    title = request.form.fetch('title', '')
    body = request.form.fetch('body', '')
    result = request.operations.posts.create_draft(author_id, title, body)
    if result.status == 201
      location = Facet.path('/posts/[id]', params: { id: result.id })
      request.flash[:notice] = 'Draft created.'
      return Facet::FormResponse.redirect(request, location).no_store
    end
    if result.status == 401
      return (if request.accepts_json?
                Response.json({ 'error' => result.error },
                              401)
              else
                Response.text(result.error, 401)
              end).no_store
    end

    Facet::FormResponse.invalid(request, errors: result.errors) do
      posts = request.operations.posts.author_posts(author_id)
      RootLayout.render(AuthorPosts.render(posts, result.errors, title, body), request)
    end.no_store
  end
end
