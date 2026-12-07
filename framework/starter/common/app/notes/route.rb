# frozen_string_literal: true

# Creates notes submitted from the list page.
module NotesRoute
  def self.post(request)
    title = request.form.fetch('title', '')
    body = request.form.fetch('body', '')
    result = request.operations.notes.create(title, body)
    return Response.redirect(Facet.path('/notes')) if result.status == 201

    invalid(request, title, body, result.errors)
  end

  def self.invalid(request, title, body, errors)
    page = NotesList.render(notes: request.operations.notes.list, title: title, body: body, errors: errors)
    Response.html(RootLayout.render(page, request), 422)
  end
  private_class_method :invalid
end
