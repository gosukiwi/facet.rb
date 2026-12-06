# frozen_string_literal: false

# Checks draft creation, owner visibility, and visitor privacy.
module PostsHTTPDraftPrivacy
  private

  def create_draft_accounts
    @owner = authenticate('/signup', 'owner@example.org', 'correct horse').fetch('Set-Cookie').split(';').first
    @other = authenticate('/signup', 'other@example.org', 'correct horse').fetch('Set-Cookie').split(';').first
  end

  def assert_draft_creation_boundaries
    assert_equal '404', get('/posts/999999999999999999').code
    guest = get('/posts/mine')
    assert_equal '/login', guest['Location']
    assert_equal 'no-store', guest.fetch('Cache-Control')
    owner = get('/posts/mine', @owner)
    assert_includes owner.body, 'action="/posts"'
    assert_equal 'no-store', owner.fetch('Cache-Control')
    assert_unauthorized_draft_creation
  end

  def assert_unauthorized_draft_creation
    @attributes = { 'title' => 'Private unique Éclair', 'body' => 'Owner draft' }
    assert_equal '401', post('/posts', @attributes, '').code
    assert_equal '401', post('/api/posts', @attributes, '').code
    assert_equal '422', post('/posts', { 'title' => 'Incomplete' }, @owner).code
  end

  def create_private_draft
    created = post('/posts', @attributes.merge('author_id' => '2', 'published' => '1'), @owner)
    assert_equal '303', created.code
    @detail = created.fetch('Location')
    @api_detail = "/api#{@detail}"
  end

  def assert_owner_draft_visibility
    assert_includes get('/posts/mine', @owner).body, @attributes.fetch('title')
    refute_includes get('/posts/mine', @other).body, @attributes.fetch('title')
    assert_draft_flash_once
  end

  def assert_draft_flash_once
    first = get(@detail, @owner)
    assert_includes first.body, @attributes.fetch('body')
    assert_includes first.body, 'Draft created.'
    reloaded = get(@detail, @owner)
    refute_includes reloaded.body, 'Draft created.'
    assert_equal 'no-store', reloaded.fetch('Cache-Control')
    assert_equal '200', get(@api_detail, @owner).code
  end

  def assert_hidden_draft(visitor)
    assert_hidden_html(visitor)
    assert_hidden_json(visitor)
    assert_equal '404', get(@api_detail, visitor).code
    %w[publish edit delete].each do |action|
      visitor.empty? ? assert_guest_change(action) : assert_hidden_change(visitor, action)
    end
  end

  def assert_hidden_html(visitor)
    missing = get('/posts/999999999999999999', visitor)
    hidden = get(@detail, visitor)
    assert_equal '404', hidden.code
    assert_equal missing.body, hidden.body
    assert_includes missing.body, 'Page not found'
    assert_equal 'no-store', hidden.fetch('Cache-Control')
    assert_equal 'no-store', missing.fetch('Cache-Control')
  end

  def assert_hidden_json(visitor)
    hidden = get(@detail, visitor, accept: 'application/json')
    missing = get('/posts/999999999999999999', visitor, accept: 'application/json')
    assert_equal '404', hidden.code
    assert_equal missing.body, hidden.body
    assert_equal 'no-store', hidden.fetch('Cache-Control')
    assert_equal 'no-store', missing.fetch('Cache-Control')
    assert_equal 'Accept', hidden.fetch('Vary')
  end

  def assert_hidden_change(visitor, action)
    hidden = post(@detail, { 'action' => action }, visitor)
    missing = post('/posts/999999999999999999', { 'action' => action }, visitor)
    assert_equal '404', hidden.code
    assert_equal missing.body, hidden.body
    assert_includes missing.body, 'Page not found'
    assert_equal 'no-store', hidden.fetch('Cache-Control')
    assert_equal 'no-store', missing.fetch('Cache-Control')
    assert_equal '404', post(@api_detail, { 'action' => action }, visitor).code
  end

  def assert_draft_unlisted
    assert_equal [], JSON.parse(get('/api/posts', @owner).body)
    assert_equal [], JSON.parse(get('/api/search?q=unique', @owner).body)
    refute_includes get('/posts?q=unique', @owner).body, 'Private unique Éclair'
  end
end
