require_relative "post_form.client.rbx"

module AuthorPosts
  def self.render(posts, error, title, body)
    items = posts.map { |post| AuthorPosts.item(post) }
    <section>
      <h1>Your posts</h1>
      <PostForm error={error} title={title} body={body} />
      <ul>{items}</ul>
    </section>
  end

  def self.item(post)
    state = post.published ? "Published" : "Draft"
    <li><a href={"/posts/#{post.id}"}>{post.title}</a> <span>{state}</span></li>
  end
end
