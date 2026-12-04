module PostsRoute
  def self.get(operations, _params)
    posts = operations.posts.list_posts.map do |post|
      {"id" => post.id, "title" => post.title, "body" => post.body}
    end
    Response.json(posts)
  end

  def self.post(operations, _params, form)
    result = operations.posts.create_post(form.fetch("title", ""), form.fetch("body", ""))
    return Response.json({"error" => result.error}, 422) if result.id == 0

    Response.json({"id" => result.id}, 201)
  end
end
