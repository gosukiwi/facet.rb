require_relative "post_editor.rbx"
import_css "./post_detail.module.css", as: PostDetailStyles

module PostDetail
  def self.render(post, owner, error, title, body)
    label = post.published ? "Published" : "Draft"
    editor = PostEditor.render(post, error, title, body) if owner
    <article class={PostDetailStyles.article}>
      <a class="back_link" href="/posts">← Browse posts</a>
      <p class="eyebrow">{label}</p>
      <h1>{post.title}</h1>
      <div class={PostDetailStyles.body}>{post.body}</div>
      {editor}
    </article>
  end
end
