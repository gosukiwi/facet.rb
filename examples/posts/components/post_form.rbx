module PostForm
  def self.render(error:)
    <form method="post" action="/posts" data-ruby-component="character_count">
      <p role="alert">{error}</p>
      <p><label>Title <input name="title" required="required" /></label></p>
      <p><label>Body <textarea id="post-body" name="body" required="required"></textarea></label></p>
      <p><output for="post-body" data-singular="character" data-plural="characters" aria-live="polite"></output></p>
      <button type="submit">Create post</button>
    </form>
  end
end
