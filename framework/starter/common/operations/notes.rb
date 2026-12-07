# frozen_string_literal: true

# Describes the result of a note change.
NoteResult = Struct.new(:status, :errors)

# Validates input and coordinates note persistence.
class NoteOperations
  def initialize(notes)
    @notes = notes
  end

  def ready?
    @notes.ready?
  end

  def table_ready?
    @notes.table_ready?
  end

  def list
    @notes.list
  end

  def find(id)
    return nil unless valid_id?(id)

    @notes.find(id)
  end

  def create(title, body)
    title = title.strip
    body = body.strip
    errors = validate(title, body)
    return NoteResult.new(422, errors) unless errors.empty?

    @notes.insert(title, body)
    NoteResult.new(201, {})
  end

  def update(id, title, body)
    return NoteResult.new(404, {}) unless valid_id?(id)

    title = title.strip
    body = body.strip
    errors = validate(title, body)
    unless errors.empty?
      return NoteResult.new(404, {}) unless @notes.find(id)

      return NoteResult.new(422, errors)
    end

    status = @notes.update(id, title, body) ? 200 : 404
    NoteResult.new(status, {})
  end

  def delete(id)
    return false unless valid_id?(id)

    @notes.delete(id)
  end

  private

  def valid_id?(id)
    id.match?(/\A[1-9][0-9]{0,17}\z/)
  end

  def validate(title, body)
    errors = {}
    errors['title'] = ['Enter a title.'] if title.empty?
    errors['body'] = ['Enter a body.'] if body.empty?
    errors
  end
end
