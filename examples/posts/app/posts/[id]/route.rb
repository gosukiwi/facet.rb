module PostDetailRoute
  def self.get(operations, params, request)
    author_id = operations.accounts.author_id(request.cookie("session"))
    post = operations.posts.find_post(params.fetch("id"), author_id)
    return Response.text("Not found", 404).no_store if post.nil?

    page = PostDetail.render(post, post.owned_by?(author_id), "", post.title, post.body)
    Response.html(RootLayout.render(page)).no_store
  end

  def self.post(operations, params, form, request)
    id = params.fetch("id")
    author_id = operations.accounts.author_id(request.cookie("session"))
    action = form.fetch("action", "")
    title = form.fetch("title", "")
    body = form.fetch("body", "")
    result = operations.posts.change_post(id, author_id, action, title, body)
    if result.status == 200
      return Response.redirect(action == "delete" ? "/posts/mine" : "/posts/#{result.id}")
    end
    return Response.text("Not found", 404).no_store if result.status == 404

    post = operations.posts.find_post(id, author_id)
    return Response.text("Not found", 404).no_store if post.nil?

    page = PostDetail.render(post, true, result.error, title, body)
    Response.html(RootLayout.render(page), result.status).no_store
  end
end
