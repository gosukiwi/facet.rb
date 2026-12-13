# frozen_string_literal: true

require 'minitest/autorun'
require 'sqlite3'
require_relative '../framework/migrate'

class StarterMigrationTest < Minitest::Test
  def test_sqlite_and_postgresql_starters_expose_their_up_migration
    %w[sqlite postgresql].each do |adapter|
      app = File.expand_path("../framework/starter/#{adapter}", __dir__)
      migrations = Facet::Migrate.files(app)

      assert_equal 1, migrations.length, "#{adapter} starter should expose one migration"
      assert_equal File.join(app, 'migrations', '001_create_notes.up.sql'), migrations.first[:up_path]
    end
  end

  def test_sqlite_never_reuses_a_deleted_note_id
    db = SQLite3::Database.new(':memory:')
    migration = Facet::Migrate.files(File.expand_path('../framework/starter/sqlite', __dir__)).first
    db.execute_batch(File.read(migration[:up_path]))
    db.execute("INSERT INTO notes (title, body) VALUES ('old', 'old')")
    db.execute('DELETE FROM notes')
    db.execute("INSERT INTO notes (title, body) VALUES ('replacement', 'safe')")
    assert_equal 2, db.get_first_value('SELECT id FROM notes')
  ensure
    db&.close
  end
end
