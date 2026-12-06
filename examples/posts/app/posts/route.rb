# frozen_string_literal: true

# Creates posts from submitted forms.
module PostsFormRoute
  def self.post(request)
    author_id = request.session.fetch('author_id', 0)
    form = request.form
    title = form.fetch('title', '')
    body = form.fetch('body', '')
    result = request.operations.posts.create_draft(author_id, title, body)
    case result.status
    when 201 then draft_created(request, result.id)
    when 401 then sign_in_required(request, result.error)
    else invalid_draft(request, result.errors, author_id, title, body)
    end
  end

  def self.draft_created(request, id)
    location = Facet.path('/posts/[id]', params: { id: id })
    request.flash[:notice] = 'Draft created.'
    Facet::FormResponse.redirect(request, location).no_store
  end
  private_class_method :draft_created

  def self.sign_in_required(request, error)
    response = request.accepts_json? ? Response.json({ 'error' => error }, 401) : Response.text(error, 401)
    response.no_store
  end
  private_class_method :sign_in_required

  def self.invalid_draft(request, errors, author_id, title, body)
    Facet::FormResponse.invalid(request, errors: errors) do
      posts = request.operations.posts.author_posts(author_id)
      RootLayout.render(AuthorPosts.render(posts: posts, errors: errors, title: title, body: body), request)
    end.no_store
  end
  private_class_method :invalid_draft
end
