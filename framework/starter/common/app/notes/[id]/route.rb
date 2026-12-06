# frozen_string_literal: true

# Updates a note submitted from its edit page.
module NoteRoute
  def self.post(request)
    id = request.params.fetch('id')
    title = request.form.fetch('title', '')
    body = request.form.fetch('body', '')
    result = request.operations.notes.update(id, title, body)
    return request.not_found if result.status == 404
    return Response.redirect(Facet.path('/notes')) if result.status == 200

    invalid(request, id, title, body, result.errors)
  end

  def self.invalid(request, id, title, body, errors)
    note = request.operations.notes.find(id)
    return request.not_found unless note

    page = NoteEdit.render(note: note, title: title, body: body, errors: errors)
    Response.html(RootLayout.render(page, request), 422)
  end
  private_class_method :invalid
end
