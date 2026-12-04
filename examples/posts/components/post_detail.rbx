require_relative "post_editor.rbx"

module PostDetail
  def self.render(post, owner, error, title, body)
    label = post.published ? "Published" : "Draft"
    editor = PostEditor.render(post, error, title, body) if owner
    <article>
      <p><a href="/posts">Browse posts</a></p>
      <h1>{post.title}</h1>
      <p>{label}</p>
      <p style="white-space: pre-wrap">{post.body}</p>
      {editor}
    </article>
  end
end
