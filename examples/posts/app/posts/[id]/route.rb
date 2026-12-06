module PostDetailRoute
  def self.get(operations, params, request)
    author_id = request.session.fetch("author_id", 0)
    post = operations.posts.find_post(params.fetch("id"), author_id)
    return request.not_found.no_store if post.nil?

    page = PostDetail.render(post, post.owned_by?(author_id), "", post.title, post.body)
    metadata = {}
    if post.published
      metadata = {"title" => post.title, "description" => post.body.gsub(/[[:space:]]+/, " ").strip[0, 160]}
    end
    Response.html(RootLayout.render(page, metadata: metadata)).no_store
  end

  def self.post(operations, params, form, request)
    id = params.fetch("id")
    author_id = request.session.fetch("author_id", 0)
    action = form.fetch("action", "")
    title = form.fetch("title", "")
    body = form.fetch("body", "")
    result = operations.posts.change_post(id, author_id, action, title, body)
    if result.status == 200
      return Response.redirect(action == "delete" ? "/posts/mine" : "/posts/#{result.id}")
    end
    return request.not_found.no_store if result.status == 404

    post = operations.posts.find_post(id, author_id)
    return request.not_found.no_store if post.nil?

    page = PostDetail.render(post, true, result.error, title, body)
    Response.html(RootLayout.render(page), result.status).no_store
  end
end
