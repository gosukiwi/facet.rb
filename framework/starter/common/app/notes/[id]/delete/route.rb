# frozen_string_literal: true

# Deletes a note.
module DeleteNoteRoute
  def self.post(request)
    return request.not_found unless request.operations.notes.delete(request.params.fetch('id'))

    Response.redirect(Facet.path('/notes'))
  end
end
