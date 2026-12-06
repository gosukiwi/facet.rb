require_relative "publish_post.client.rbx"

module PostEditor
  def self.render(post:, error:, title:, body:)
    action = Facet.path("/posts/[id]", params: {id: post.id})
    publish_form = PostEditor.publish_form(action, Facet.path("/api/posts/[id]", params: {id: post.id})) unless post.published
    <section class="editor">
      <p class="eyebrow">Author workspace</p>
      <h2>Edit post</h2>
      <p class="error" role="alert">{error}</p>
      <form class="stack" method="post" action={action}>
        <label>Title <input type="text" name="title" value={title} /></label>
        <label>Body <textarea name="body">{body}</textarea></label>
        <button name="action" value="edit" type="submit">Save changes</button>
      </form>
      <div class="editor_actions">
        {publish_form}
        <form method="post" action={action}>
          <button class="button_danger" name="action" value="delete" type="submit">Delete post</button>
        </form>
      </div>
      <p><a class="text_link" href={Facet.path("/posts/mine")}>← Your posts</a></p>
    </section>
  end

  def self.publish_form(path, publish_url)
    <PublishPost value={{"path" => path, "publish_url" => publish_url}} />
  end
end
