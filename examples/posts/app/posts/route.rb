module PostsFormRoute
  def self.post(operations, _params, form, request)
    title = form.fetch("title", "")
    body = form.fetch("body", "")
    result = operations.posts.create_post(title, body)
    if request.accepts_json?
      return Response.json({"error" => result.error}, 422) if result.id == 0

      return Response.json({"id" => result.id}, 201)
    end

    if result.id == 0
      Response.html(RootLayout.render(PostsPage.render(operations, {}, result.error, title, body)), 422)
    else
      Response.redirect("/posts/#{result.id}")
    end
  end
end
