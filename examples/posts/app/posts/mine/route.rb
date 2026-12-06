# frozen_string_literal: true

# Shows posts belonging to the signed-in author.
module AuthorPostsRoute
  SETTINGS = { cache_control: 'no-store' }.freeze

  def self.get(request)
    author_id = request.session.fetch('author_id', 0)
    return Response.redirect(Facet.path('/login')) if author_id.zero?

    posts = request.operations.posts.author_posts(author_id)
    Response.html(RootLayout.render(AuthorPosts.render(posts: posts, errors: {}, title: '', body: ''), request))
  end
end
