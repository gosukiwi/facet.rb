# frozen_string_literal: false

# Checks publication, editing, deletion, and API ownership of posts.
module PostsHTTPDraftPublication
  private

  def publish_draft_and_restart
    published = post(@detail, { 'action' => 'publish' }, @owner)
    assert_equal @detail, published.fetch('Location')
    assert_equal 'no-store', published.fetch('Cache-Control')
    stop_server
    start_server
  end

  def assert_published_search
    assert_includes get(@detail).body, 'Owner draft'
    assert_equal '200', get(@api_detail).code
    results = get('/posts?q=unique').body
    assert_includes results, @detail
    assert_includes results, '<label>Search titles <input type="search" name="q" value="unique"'
    assert_includes get('/api/search?q=unique').body, 'Private unique Éclair'
    assert_accented_search
  end

  def assert_accented_search
    assert_includes get('/api/search?q=%C3%89CLAIR').body, 'Private unique Éclair'
    assert_equal [], JSON.parse(get('/api/search?q=%C3%A9clair').body)
  end

  def assert_owner_update_and_delete
    assert_equal '404', post(@api_detail, { 'action' => 'delete' }, @other).code
    assert_equal '422', post(@detail, { 'action' => 'edit', 'title' => '', 'body' => 'Invalid' }, @owner).code
    assert_equal @detail,
                 post(@detail, { 'action' => 'edit', 'title' => 'Public update', 'body' => 'Current body' },
                      @owner).fetch('Location')
    assert_includes get(@detail).body, 'Public update'
    refute_includes get(@detail, @other).body, 'value="delete"'
    assert_updated_draft
    assert_draft_deletion
  end

  def assert_updated_draft
    assert_equal 'Public update', JSON.parse(get(@api_detail).body).fetch('title')
    assert_equal [], JSON.parse(get('/api/search?q=unique').body)
  end

  def assert_draft_deletion
    assert_equal '/posts/mine', post(@detail, { 'action' => 'delete' }, @owner).fetch('Location')
    assert_equal '404', get(@detail).code
    assert_equal '404', get(@api_detail, @owner).code
    assert_equal [], JSON.parse(get('/api/posts').body)
    assert_equal [], JSON.parse(get('/api/search?q=public').body)
  end

  def assert_other_author_api_workflow
    created = post('/api/posts', { 'title' => 'API draft', 'body' => 'API content' }, @other)
    assert_equal '201', created.code
    api_created = "/api/posts/#{JSON.parse(created.body).fetch('id')}"
    assert_equal '404', get(api_created, @owner).code
    assert_api_publication_and_deletion(api_created)
  end

  def assert_api_publication_and_deletion(api_created)
    assert_equal '200', post(api_created, { 'action' => 'publish' }, @other).code
    assert_equal '200', post(api_created, { 'action' => 'edit', 'title' => 'API published', 'body' => 'API content' },
                             @other).code
    assert_equal 'API published', JSON.parse(get(api_created).body).fetch('title')
    assert_equal '200', post(api_created, { 'action' => 'delete' }, @other).code
    assert_equal '404', get(api_created).code
  end
end
