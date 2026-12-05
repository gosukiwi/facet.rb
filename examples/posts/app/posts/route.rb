module PostsFormRoute
  def self.post(operations, _params, form, request)
    author_id = operations.accounts.author_id(request.cookie("session"))
    title = form.fetch("title", "")
    body = form.fetch("body", "")
    result = operations.posts.create_draft(author_id, title, body)
    if request.accepts_json?
      return Response.json({"error" => result.field_error, "field" => result.field}, 422).no_store if result.status == 422
      return Response.json({"error" => result.error}, result.status).no_store unless result.status == 201

      return Response.json({"id" => result.id}, 201).no_store
    end

    return Response.redirect("/posts/#{result.id}") if result.status == 201
    return Response.text(result.error, result.status).no_store if result.status == 401

    posts = operations.posts.author_posts(author_id)
    page = AuthorPosts.render(posts, result.error, title, body)
    Response.html(RootLayout.render(page), result.status).no_store
  end
end
