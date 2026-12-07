module NoteForm
  def self.render(action:, title:, body:, errors:, button:)
    title_error = errors.fetch("title", []).join(" ")
    body_error = errors.fetch("body", []).join(" ")
    <form method="post" action={action} class="note_form">
      <label for="title">Title</label>
      <input id="title" name="title" value={title} />
      <p class="error">{title_error}</p>
      <label for="body">Body</label>
      <textarea id="body" name="body" rows="6">{body}</textarea>
      <p class="error">{body_error}</p>
      <button type="submit">{button}</button>
    </form>
  end
end
