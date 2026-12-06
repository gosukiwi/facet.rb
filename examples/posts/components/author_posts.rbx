require_relative "post_form.client.rbx"
import_css "./author_posts.module.css", as: AuthorPostsStyles

module AuthorPosts
  def self.render(posts:, errors:, title:, body:)
    items = posts.map { |post| AuthorPosts.item(post) }
    empty = items.empty? ? "No posts yet. Start a draft to begin." : ""
    <section class="page">
      <div class="page_heading">
        <div>
          <p class="eyebrow">Author workspace</p>
          <h1>Your posts</h1>
          <p class="intro">Start a draft or return to your work.</p>
        </div>
      </div>
      <div class={AuthorPostsStyles.workspace}>
        <section>
          <h2>New draft</h2>
          <p class="muted">Your post will be saved as a draft until you publish it.</p>
          <PostForm action={Facet.path("/posts")} form_id="draft" errors={errors} value={{"title" => title, "body" => body}} />
        </section>
        <section>
          <h2>Your writing</h2>
          <p class="muted">{empty}</p>
          <ul class={AuthorPostsStyles.list} role="list">{items}</ul>
        </section>
      </div>
    </section>
  end

  def self.item(post)
    state = post.published ? "Published" : "Draft"
    <li class={AuthorPostsStyles.item}>
      <a href={Facet.path("/posts/[id]", params: {id: post.id})}>{post.title}</a>
      <span>{state}</span>
    </li>
  end
end
