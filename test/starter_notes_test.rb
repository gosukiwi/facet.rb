# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../framework/starter/common/operations/notes'

class StarterNotesTest < Minitest::Test
  class Repository
    attr_reader :inserted

    def insert(title, body)
      @inserted = [title, body]
      1
    end
  end

  def test_create_validates_and_persists_trimmed_input
    repository = Repository.new
    notes = NoteOperations.new(repository)
    assert_equal 422, notes.create('', 'body').status
    assert_nil repository.inserted
    assert_equal 201, notes.create(' Title ', ' Body ').status
    assert_equal %w[Title Body], repository.inserted
  end
end
