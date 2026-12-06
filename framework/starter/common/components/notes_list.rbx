require_relative "./note_form.rbx"

module NotesList
  def self.render(notes:, title:, body:, errors:)
    items = notes.map do |note|
      <li><a href={Facet.path("/notes/[id]", params: { id: note.id })}>{note.title}</a></li>
    end
    message = notes.empty? ? "No notes yet. Add your first note below." : "Select a note to edit it."
    <section>
      <p class="eyebrow">Your workspace</p>
      <h1>Notes</h1>
      <p>{message}</p>
      <ul class="notes">{items}</ul>
      <h2>New note</h2>
      <NoteForm action={Facet.path("/notes")} title={title} body={body} errors={errors} button="Create note" />
    </section>
  end
end
