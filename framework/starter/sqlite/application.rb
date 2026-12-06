# frozen_string_literal: true

require 'ostruct'
require 'facet/application'
require 'facet/environment'
require 'facet/sqlite'
require_relative 'repositories/notes'
require_relative 'operations/notes'

DATABASE_LABEL = 'SQLite'
Application = Facet::Application.new(
  database: lambda { |_build, args|
    environment = Facet::Environment.new
    path = args[0] || environment.fetch('FACET_DATABASE', 'development.sqlite3')
    raise 'FACET_DATABASE must be a SQLite path' if path.empty? || path.include?('://')

    Facet::SQLite.open(path)
  },
  operations: lambda { |services|
    OpenStruct.new(notes: NoteOperations.new(NotesRepository.new(services.database)))
  }
)
