module PostsAction
  def self.run(operations, form)
    result = operations.create_post(form.fetch("title", ""), form.fetch("body", ""))
    if result.id == 0
      Response.html(RootLayout.render(PostsPage.render(operations, {}, result.error)), 422)
    else
      Response.redirect("/posts/#{result.id}")
    end
  end
end
