require_relative "../../components/notes_list.rbx"

module NotesPage
  def self.render(request)
    NotesList.render(notes: request.operations.notes.list, title: "", body: "", errors: {})
  end
end
