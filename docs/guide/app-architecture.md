# App architecture

Open the notes app you created in [Getting started](getting-started.md).
Visit `/notes` and submit a note with a title and a body. Then try again
with a title that contains only spaces. The same route handles both
requests. Only the first one writes to the database.

## Follow a note submission

1. The browser submits the form to `POST /notes`. Facet calls `NotesRoute.post` in `app/notes/route.rb`. The handler reads the form fields and calls `request.operations.notes.create(title, body)`.
2. In `operations/notes.rb`, `NoteOperations#create` trims both fields. If either field is empty, it returns the field errors to the handler. The handler renders the form with the submitted values and a 422 response.
3. If both fields have text, the operation calls `NotesRepository#insert` in `repositories/notes.rb`. The repository runs the SQL insert. The operation returns a result with status 201.
4. The handler redirects the browser to `/notes`. On the new GET request, `app/notes/page.rbx` calls `request.operations.notes.list` and passes the notes to `NotesList.render`.

## Where to make a change

| Change | File in the starter app |
| --- | --- |
| Change where the browser goes after a save. | Edit the [route handler](routing.md) in `app/notes/route.rb`. |
| Limit the length of a title on both create and update. | Edit `validate` in [`operations/notes.rb`](operations.md). |
| Show the oldest notes first. | Change `ORDER BY` in the [repository](repositories.md) in `repositories/notes.rb`. |
| Change how the form displays errors. | Edit the [view](views-and-browser.md) in `components/note_form.rbx`. |
| Add a column to the notes table. | Add a [migration](data-and-migrations.md#migrations) in `migrations/`. |

## How Facet finds the code

Facet finds pages and route handlers by their filenames under `app/`.
You choose how to organize operations and repositories. The starter app
loads those Ruby classes with `require_relative` in `application.rb` and
passes a repository to each operation object.

The [operations guide](operations.md) explains how the object you build
in `application.rb` becomes available through `request.operations`.
