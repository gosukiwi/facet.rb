# frozen_string_literal: true

# Locates the notes table in PostgreSQL's search path.
module NotesSchema
  QUERY = "SELECT 1 WHERE to_regclass('notes') IS NOT NULL"
end
