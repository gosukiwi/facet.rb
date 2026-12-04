module PostsAction
  def self.run(operations, form)
    title = form.fetch("title", "")
    body = form.fetch("body", "")
    result = operations.create_post(title, body)
    if result.id == 0
      Response.html(RootLayout.render(PostsPage.render(operations, {}, result.error, title, body)), 422)
    else
      Response.redirect("/posts/#{result.id}")
    end
  end
end
