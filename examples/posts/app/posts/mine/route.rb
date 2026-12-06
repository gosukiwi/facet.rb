module AuthorPostsRoute
  SETTINGS = {cache_control: "no-store"}

  def self.get(operations, _params, request)
    author_id = request.session.fetch("author_id", 0)
    return Response.redirect("/login") if author_id == 0

    posts = operations.posts.author_posts(author_id)
    Response.html(RootLayout.render(AuthorPosts.render(posts, {}, "", "")))
  end
end
