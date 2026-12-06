require_relative "../../components/post_link.rbx"
require_relative "../../components/post_search.client.rbx"

module PostsPage
  def self.render(request)
    query = request.params.fetch("q", "").to_s
    links = request.operations.posts.search_posts(query).map { |post| PostLink.render(post: post) }
    empty = links.empty? ? "No posts found." : ""
    description = "Ideas, stories, and notes from our authors."
    <section class="page">
      <Metadata title="Browse posts | Facet.rb Posts" description={description} />
      <div class="page_heading">
        <div>
          <h1>Posts</h1>
          <p class="intro">{description}</p>
        </div>
        <a class="text_link" href={Facet.path("/posts/mine")}>Your posts <span aria-hidden="true">↗</span></a>
      </div>
      <PostSearch id="posts-search" action={Facet.path("/posts")} search_url={Facet.path("/api/search")} value={{"query" => query, "search_url" => Facet.path("/api/search")}} />
      <p class="muted">{empty}</p>
      <ul class="post_list" role="list">{links}</ul>
    </section>
  end
end
