# frozen_string_literal: true

# Handles changes to an individual post.
module PostDetailRoute
  SETTINGS = { cache_control: 'no-store', constraints: { id: /[1-9][0-9]{0,17}/ } }.freeze

  def self.post(request)
    id = request.params.fetch('id')
    author_id = request.session.fetch('author_id', 0)
    form = request.form
    action = form.fetch('action', '')
    result = change_post(request, id, author_id, action)
    case result.status
    when 200 then Response.redirect(success_path(action, result.id))
    when 404 then request.not_found.no_store
    else invalid_change(request, id, author_id, result)
    end
  end

  def self.success_path(action, id)
    return Facet.path('/posts/mine') if action == 'delete'

    Facet.path('/posts/[id]', params: { id: id })
  end
  private_class_method :success_path

  def self.change_post(request, id, author_id, action)
    form = request.form
    request.operations.posts.change_post(id, author_id, action, form.fetch('title', ''), form.fetch('body', ''))
  end
  private_class_method :change_post

  def self.invalid_change(request, id, author_id, result)
    post = request.operations.posts.find_post(id, author_id)
    return request.not_found.no_store if post.nil?

    form = request.form
    page = PostDetail.render(
      post: post, owner: true, error: result.error, title: form.fetch('title', ''),
      body: form.fetch('body', ''), notice: nil
    )
    Response.html(RootLayout.render(page, request), result.status).no_store
  end
  private_class_method :invalid_change
end
