require_relative "post_editor.rbx"
import_css "./post_detail.module.css", as: PostDetailStyles

module PostDetail
  def self.render(post:, owner:, error:, title:, body:, notice:)
    label = post.published ? "Published" : "Draft"
    editor = PostEditor.render(post: post, error: error, title: title, body: body) if owner
    notice_html = render_notice(notice) if notice
    <article class={PostDetailStyles.article}>
      {render_metadata(post) if post.published && error.empty?}
      <a class="back_link" href={Facet.path("/posts")}>← Browse posts</a>
      {notice_html}
      <p class="eyebrow">{label}</p>
      <h1>{post.title}</h1>
      <div class={PostDetailStyles.body}>{post.body}</div>
      {editor}
    </article>
  end

  def self.render_metadata(post)
    description = post.body.gsub(/[[:space:]]+/, " ").strip[0, 160]
    <Metadata title={post.title} description={description} />
  end
  private_class_method :render_metadata

  def self.render_notice(notice)
    <p role="status">{notice}</p>
  end
end
