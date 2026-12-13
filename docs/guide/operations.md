# Operations

An operation is a Ruby method that performs a task for your app. In the
notes app, both `create` and `update` check that a note has a title and a
body. Keeping that rule in `NoteOperations` lets both handlers use the
same validation.

## Call an operation

The form handler in `app/notes/route.rb` reads the fields and decides
how to respond. It passes the field values to the operation.

```ruby
def self.post(request)
  title = request.form.fetch('title', '')
  body = request.form.fetch('body', '')
  result = request.operations.notes.create(title, body)
  return Response.redirect(Facet.path('/notes')) if result.status == 201

  invalid(request, title, body, result.errors)
end
```

The handler's `invalid` method renders the form with the original values
and the errors. The operation can trim the values it saves without
changing what the user sees after a failed submission.

## Validate before writing

Here are the parts of `operations/notes.rb` that create a note.

```ruby
NoteResult = Struct.new(:status, :errors)

class NoteOperations
  def initialize(notes)
    @notes = notes
  end

  def create(title, body)
    title = title.strip
    body = body.strip
    errors = validate(title, body)
    return NoteResult.new(422, errors) unless errors.empty?

    @notes.insert(title, body)
    NoteResult.new(201, {})
  end

  private

  def validate(title, body)
    errors = {}
    errors['title'] = ['Enter a title.'] if title.empty?
    errors['body'] = ['Enter a body.'] if body.empty?
    errors
  end
end
```

Your app chooses the return value. Here, `NoteResult` gives the handler
a status and a list of errors for each invalid field. A read operation
like `list` can return an array of notes.

## Set up request.operations

Facet calls the `operations:` lambda in `application.rb` for each HTTP
handler slot. The return value becomes `request.operations` for requests
that slot handles. The starter app uses this option in `Facet::Application.new`.

```ruby
operations: lambda { |services|
  notes = NotesRepository.new(services.database)
  OpenStruct.new(notes: NoteOperations.new(notes))
}
```

The `notes:` key gives the handler its `request.operations.notes` reader.
You can also return a single `NoteOperations` instance and call
`request.operations.create(title, body)` directly.

Keep the [repository](repositories.md) in an instance variable. Keep the
current user's ID and form values in method arguments or local variables.
A slot can handle another user's request later.

[Background jobs](jobs.md) receive the worker's own operations object.
A job can call the same methods as a route handler without an HTTP request.

## Test the rule

Save this [operation test](testing-and-deploy.md#operation-tests) as
`test/operations/notes_test.rb` in the starter app. The test fails if
the operation tries to save a blank title.

```ruby
require_relative '../../operations/notes'

class RejectNoteWrites
  def insert(title, body)
    raise 'Unexpected insert'
  end
end

test 'a blank title prevents a write' do
  notes = NoteOperations.new(RejectNoteWrites.new)
  result = notes.create('   ', 'Remember the milk')
  assert_equal 422, result.status
  assert_equal ['Enter a title.'], result.errors.fetch('title')
end
```

Run `facet test test/operations/notes_test.rb` in the app directory.
