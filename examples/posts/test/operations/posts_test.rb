# frozen_string_literal: false

require_relative '../../operations/posts'

test 'guests cannot create drafts' do
  result = PostOperations.new(nil).create_draft(0, 'Private draft', 'Draft body')

  assert_equal 401, result.status
  assert_equal 'Sign in to create a draft.', result.error
end
