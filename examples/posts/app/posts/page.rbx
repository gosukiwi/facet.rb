require_relative "../../components/post_form.client.rbx"
require_relative "../../components/post_link.rbx"

module PostsPage
  def self.render(operations, _params, error = "", title = "", body = "")
    links = operations.posts.list_posts.map { |post| PostLink.render(post: post) }
    <section>
      <h1>Posts</h1>
      <PostForm error={error} title={title} body={body} />
      <ul>{links}</ul>
    </section>
  end
end
