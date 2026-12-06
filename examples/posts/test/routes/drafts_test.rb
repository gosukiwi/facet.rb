# frozen_string_literal: false

require 'nokolexbor'

test 'a draft is visible to its author' do
  author = browser_session
  guest = browser_session

  signup = author.post('/signup', form: { 'email' => 'author@example.org', 'password' => 'correct horse' })
  assert_equal 303, signup.status

  other = browser_session
  other.post('/login', form: { 'email' => 'author@example.org', 'password' => 'correct horse' })
  prior = author.post('/posts', form: { 'title' => 'Earlier', 'body' => 'Earlier body' }, accept: :json)
  prior_location = prior.json.fetch('location')
  draft = author.post('/posts', form: { 'title' => 'Private draft', 'body' => 'Draft body' }, accept: :json)
  assert_equal 200, draft.status
  location = draft.json.fetch('location')
  assert_equal true, location.match?(%r{\A/posts/[1-9][0-9]*\z})

  other_detail = other.get(location)
  assert_equal 200, other_detail.status
  assert_equal false, other_detail.body.include?('Draft created.')
  assert_equal false, author.get(prior_location).body.include?('Draft created.')
  assert_equal 200, author.get('/assets/global.css').status
  assert_equal 200, author.get('/posts').status
  invalid = author.post('/posts', form: { 'title' => '', 'body' => '' })
  assert_equal 422, invalid.status
  detail = author.get(location)
  assert_includes detail.body, 'Draft created.'
  assert_equal false, author.get(location).body.include?('Draft created.')
  assert_equal 200, detail.status
  assert_includes detail.body, 'Draft body'
  assert_equal 404, guest.get(location).status
end

test 'enhanced draft validation returns every field error' do
  author = browser_session
  author.post('/signup', form: { 'email' => 'validation@example.org', 'password' => 'correct horse' })
  response = author.post('/posts', form: { 'title' => 'x' * 121, 'body' => ' ' }, accept: :json)
  assert_equal 422, response.status
  assert_equal({ 'title' => ['Use at most 120 characters for the title.'], 'body' => ['Enter a body.'] },
               response.json.fetch('errors'))
  body_too_long = author.post('/posts', form: { 'title' => 'Title', 'body' => 'x' * 4001 }, accept: :json)
  assert_equal 422, body_too_long.status
  assert_equal({ 'body' => ['Use at most 4,000 characters for the body.'] }, body_too_long.json.fetch('errors'))
end

test 'native draft validation retains submitted values' do
  author = browser_session
  author.post('/signup', form: { 'email' => 'native@example.org', 'password' => 'correct horse' })
  title = 'x' * 121
  body = 'Retained body'

  response = author.post('/posts', form: { 'title' => title, 'body' => body })
  assert_equal 422, response.status
  assert_includes response.body, 'Use at most 120 characters'
  document = Nokolexbor::HTML(response.body)
  assert_equal title, document.at_css('input[name="title"]')['value']
  assert_equal body, document.at_css('textarea[name="body"]').text
end

test 'anonymous enhanced draft creation returns its existing error response' do
  response = browser_session.post('/posts', form: { 'title' => 'Title', 'body' => 'Body' }, accept: :json)
  assert_equal 401, response.status
  assert_equal({ 'error' => 'Sign in to create a draft.' }, response.json)
end

test 'API draft validation keeps its error response shape' do
  author = browser_session
  author.post('/signup', form: { 'email' => 'api@example.org', 'password' => 'correct horse' })
  response = author.post('/api/posts', form: { 'title' => ' ', 'body' => 'Body' }, accept: :json)
  assert_equal 422, response.status
  assert_equal({ 'error' => 'Enter a title and body.' }, response.json)
end

test 'native draft validation displays both errors beside retained values' do
  author = browser_session
  author.post('/signup', form: { 'email' => 'native-mixed@example.org', 'password' => 'correct horse' })
  response = author.post('/posts', form: { 'title' => 'x' * 121, 'body' => ' ' })
  assert_equal 422, response.status
  assert_includes response.body, 'Enter a body.'
  assert_includes response.body, 'Use at most 120 characters for the title.'
  document = Nokolexbor::HTML(response.body)
  assert_equal 'x' * 121, document.at_css('input[name="title"]')['value']
  assert_equal ' ', document.at_css('textarea[name="body"]').text
  assert_equal 'true', document.at_css('input[name="title"]')['aria-invalid']
  assert_equal 'draft-title-errors', document.at_css('input[name="title"]')['aria-describedby']
  assert_includes document.at_css('#draft-title-errors').text, 'Use at most 120 characters'
  assert_includes document.at_css('#draft-body-errors').text, 'Enter a body.'
end

test 'API draft validation prioritizes missing values over length' do
  author = browser_session
  author.post('/signup', form: { 'email' => 'api-mixed@example.org', 'password' => 'correct horse' })
  response = author.post('/api/posts', form: { 'title' => 'x' * 121, 'body' => ' ' })
  assert_equal 422, response.status
  assert_equal({ 'error' => 'Enter a title and body.' }, response.json)
end

test 'editing a draft prioritizes missing values over length' do
  author = browser_session
  author.post('/signup', form: { 'email' => 'edit-mixed@example.org', 'password' => 'correct horse' })
  draft = author.post('/posts', form: { 'title' => 'Title', 'body' => 'Body' }, accept: :json)
  id = draft.json.fetch('location').split('/').last
  response = author.post("/posts/#{id}", form: { 'action' => 'edit', 'title' => 'x' * 121, 'body' => ' ' })
  assert_equal 422, response.status
  assert_includes response.body, 'Enter a title and body.'
end
