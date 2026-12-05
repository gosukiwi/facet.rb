module AuthorPostsRoute
  def self.get(operations, _params, request)
    author_id = request.session.fetch("author_id", 0)
    return Response.redirect("/login").no_store if author_id == 0

    posts = operations.posts.author_posts(author_id)
    Response.html(RootLayout.render(AuthorPosts.render(posts, "", "", ""))).no_store
  end
end
