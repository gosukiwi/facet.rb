require_relative "./note_form.rbx"

module NoteEdit
  def self.render(note:, title:, body:, errors:)
    action = Facet.path("/notes/[id]", params: { id: note.id })
    delete_action = Facet.path("/notes/[id]/delete", params: { id: note.id })
    <section>
      <a href={Facet.path("/notes")}>← All notes</a>
      <h1>Edit note</h1>
      <NoteForm action={action} title={title} body={body} errors={errors} button="Save changes" />
      <form method="post" action={delete_action} class="delete_form">
        <button type="submit" class="secondary">Delete note</button>
      </form>
    </section>
  end
end
