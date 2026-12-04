module PostEditor
  def self.render(post, error, title, body)
    action = "/posts/#{post.id}"
    publish_form = PostEditor.publish_form(action) unless post.published
    <section>
      <h2>Edit post</h2>
      <p role="alert">{error}</p>
      <form method="post" action={action}>
        <label>Title <input type="text" name="title" value={title} /></label>
        <label>Body <textarea name="body">{body}</textarea></label>
        <button name="action" value="edit" type="submit">Save changes</button>
      </form>
      {publish_form}
      <form method="post" action={action}>
        <button name="action" value="delete" type="submit">Delete post</button>
      </form>
      <p><a href="/posts/mine">Your posts</a></p>
    </section>
  end

  def self.publish_form(action)
    <form method="post" action={action}>
      <button name="action" value="publish" type="submit">Publish post</button>
    </form>
  end
end
