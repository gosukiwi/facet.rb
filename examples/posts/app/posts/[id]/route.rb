# frozen_string_literal: false

# Handles changes to an individual post.
module PostDetailRoute
  SETTINGS = { cache_control: 'no-store' }.freeze

  def self.post(request)
    id = request.params.fetch('id')
    author_id = request.session.fetch('author_id', 0)
    action = request.form.fetch('action', '')
    title = request.form.fetch('title', '')
    body = request.form.fetch('body', '')
    result = request.operations.posts.change_post(id, author_id, action, title, body)
    if result.status == 200
      return Response.redirect(action == 'delete' ? '/posts/mine' : "/posts/#{result.id}")
    end
    return request.not_found.no_store if result.status == 404

    post = request.operations.posts.find_post(id, author_id)
    return request.not_found.no_store if post.nil?

    page = PostDetail.render(post, true, result.error, title, body, nil)
    Response.html(RootLayout.render(page, request), result.status).no_store
  end
end
