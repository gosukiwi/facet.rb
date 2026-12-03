module PostsPage
  def self.render(operations, _params, error = "")
    links = operations.list_posts.map { |post| PostLink.render(post: post) }
    <section>
      <h1>Posts</h1>
      <PostForm error={error} />
      <ul>{links}</ul>
    </section>
  end
end
