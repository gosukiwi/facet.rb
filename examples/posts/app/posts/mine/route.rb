module AuthorPostsRoute
  def self.get(operations, _params, request)
    author_id = operations.accounts.author_id(request.cookie("session"))
    return Response.redirect("/login").no_store if author_id == 0

    posts = operations.posts.author_posts(author_id)
    Response.html(RootLayout.render(AuthorPosts.render(posts, "", "", ""))).no_store
  end
end
