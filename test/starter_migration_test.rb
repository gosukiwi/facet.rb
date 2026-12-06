# frozen_string_literal: true

require 'minitest/autorun'
require 'sqlite3'

class StarterMigrationTest < Minitest::Test
  def test_sqlite_never_reuses_a_deleted_note_id
    db = SQLite3::Database.new(':memory:')
    db.execute_batch(File.read(File.expand_path('../framework/starter/sqlite/migrations/001_create_notes.sql', __dir__)))
    db.execute("INSERT INTO notes (title, body) VALUES ('old', 'old')")
    db.execute('DELETE FROM notes')
    db.execute("INSERT INTO notes (title, body) VALUES ('replacement', 'safe')")
    assert_equal 2, db.get_first_value('SELECT id FROM notes')
  ensure
    db&.close
  end
end
