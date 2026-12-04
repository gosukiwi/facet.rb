module PostsRoute
  def self.get(operations, _params)
    posts = operations.posts.list_posts.map do |post|
      {"id" => post.id, "title" => post.title, "body" => post.body}
    end
    Response.json(posts).no_store
  end

  def self.post(operations, _params, form, request)
    author_id = operations.accounts.author_id(request.cookie("session"))
    result = operations.posts.create_draft(author_id, form.fetch("title", ""), form.fetch("body", ""))
    return Response.json({"error" => result.error}, result.status).no_store unless result.status == 201

    Response.json({"id" => result.id}, 201).no_store
  end
end
