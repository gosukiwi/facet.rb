require_relative "../../components/notes_list.rbx"

module NotesPage
  def self.render(request)
    unless request.operations.notes.table_ready?
      return <section>
        <h1>Set up notes</h1>
        <p>Run <code>facet build</code> and <code>facet migrate</code>, then reload this page.</p>
      </section>
    end

    NotesList.render(notes: request.operations.notes.list, title: "", body: "", errors: {})
  end
end
