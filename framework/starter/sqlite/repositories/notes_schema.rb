# frozen_string_literal: true

# Locates the notes table in SQLite's catalog.
module NotesSchema
  QUERY = "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'notes'"
end
