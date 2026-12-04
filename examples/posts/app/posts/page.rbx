require_relative "../../components/post_form.client.rbx"
require_relative "../../components/post_link.rbx"

require_relative "../../components/post_search.client.rbx"

module PostsPage
  def self.render(operations, params, error = "", title = "", body = "")
    query = params.fetch("q", "").to_s
    links = operations.posts.search_posts(query).map { |post| PostLink.render(post: post) }
    <section>
      <h1>Posts</h1>
      <PostForm error={error} title={title} body={body} />
      <PostSearch value={query} />
      <ul>{links}</ul>
    </section>
  end
end
