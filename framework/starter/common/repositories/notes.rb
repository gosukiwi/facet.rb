# frozen_string_literal: true

require_relative 'notes_schema'

# Reads and writes notes in the configured database.
class NotesRepository
  Note = Struct.new(:id, :title, :body)

  def initialize(database)
    @database = database
  end

  def ready?
    @database.execute('SELECT 1').first[0].to_i == 1
  end

  def table_ready?
    !@database.execute(NotesSchema::QUERY).empty?
  end

  def list
    @database.execute('SELECT id, title, body FROM notes ORDER BY id DESC').map { |row| note(row) }
  end

  def find(id)
    row = @database.execute('SELECT id, title, body FROM notes WHERE id = $1', [id]).first
    row && note(row)
  end

  def insert(title, body)
    @database.execute('INSERT INTO notes (title, body) VALUES ($1, $2)', [title, body])
  end

  def update(id, title, body)
    !@database.execute('UPDATE notes SET title = $1, body = $2 WHERE id = $3 RETURNING id',
                       [title, body, id]).empty?
  end

  def delete(id)
    !@database.execute('DELETE FROM notes WHERE id = $1 RETURNING id', [id]).empty?
  end

  private

  def note(row)
    Note.new(row[0].to_i, row[1].to_s, row[2].to_s)
  end
end
