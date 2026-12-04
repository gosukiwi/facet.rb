module PostAPIRoute
  def self.get(operations, params, request)
    author_id = operations.accounts.author_id(request.cookie("session"))
    post = operations.posts.find_post(params.fetch("id"), author_id)
    return Response.json({"error" => "Not found"}, 404).no_store if post.nil?

    Response.json({"id" => post.id, "title" => post.title, "body" => post.body, "published" => post.published}).no_store
  end

  def self.post(operations, params, form, request)
    author_id = operations.accounts.author_id(request.cookie("session"))
    result = operations.posts.change_post(params.fetch("id"), author_id, form.fetch("action", ""), form.fetch("title", ""), form.fetch("body", ""))
    return Response.json({"error" => result.error}, result.status).no_store unless result.status == 200

    Response.json({"id" => result.id}).no_store
  end
end
