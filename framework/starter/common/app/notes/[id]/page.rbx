require_relative "../../../components/note_edit.rbx"

module NotePage
  def self.render(request)
    note = request.operations.notes.find(request.params.fetch("id"))
    return nil unless note

    NoteEdit.render(id: note.id, title: note.title, body: note.body, errors: {})
  end
end
