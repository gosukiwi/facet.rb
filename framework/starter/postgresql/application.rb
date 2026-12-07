# frozen_string_literal: true

require 'ostruct'
require 'facet/application'
require 'facet/environment'
require 'facet/postgres'
require_relative 'repositories/notes'
require_relative 'operations/notes'

DATABASE_LABEL = 'PostgreSQL'
Application = Facet::Application.new(
  database: lambda { |_build, _args|
    url = Facet::Environment.new['FACET_DATABASE']
    unless url && (url.start_with?('postgres://') || url.start_with?('postgresql://'))
      raise 'Set FACET_DATABASE to a PostgreSQL connection URL before starting the app.'
    end

    Facet::Postgres.open(url)
  },
  operations: lambda { |services|
    OpenStruct.new(notes: NoteOperations.new(NotesRepository.new(services.database)))
  }
)
