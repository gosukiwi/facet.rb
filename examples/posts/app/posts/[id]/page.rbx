module PostPage
  def self.render(operations, params)
    post = operations.posts.find_post(params.fetch("id"))
    return nil if post.nil?

    <article>
      <p><a href="/posts">All posts</a></p>
      <h1>{post.title}</h1>
      <p>{post.body}</p>
    </article>
  end
end
