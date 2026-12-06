require_relative "../../components/post_link.rbx"
require_relative "../../components/post_search.client.rbx"

module PostsPage
  def self.render(operations, params)
    query = params.fetch("q", "").to_s
    links = operations.posts.search_posts(query).map { |post| PostLink.render(post: post) }
    empty = links.empty? ? "No posts found." : ""
    content =
      <section class="page">
        <div class="page_heading">
          <div>
            <h1>Posts</h1>
            <p class="intro">Ideas, stories, and notes from our authors.</p>
          </div>
          <a class="text_link" href="/posts/mine">Your posts <span aria-hidden="true">↗</span></a>
        </div>
        <PostSearch id="posts-search" value={query} />
        <p class="muted">{empty}</p>
        <ul class="post_list" role="list">{links}</ul>
      </section>
    Facet::RenderedPage.new(content, {"title" => "Browse posts | Facet.rb Posts",
                                      "description" => "Ideas, stories, and notes from our authors."})
  end
end
