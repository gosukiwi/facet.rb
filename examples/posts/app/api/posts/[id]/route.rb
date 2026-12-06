# frozen_string_literal: true

# Handles API requests for an individual post.
module PostAPIRoute
  SETTINGS = { constraints: { id: /[1-9][0-9]{0,17}/ } }.freeze

  def self.get(request)
    author_id = request.session.fetch('author_id', 0)
    post = request.operations.posts.find_post(request.params.fetch('id'), author_id)
    return Response.json({ 'error' => 'Not found' }, 404).no_store if post.nil?

    Response.json({ 'id' => post.id, 'title' => post.title, 'body' => post.body,
                    'published' => post.published }).no_store
  end

  def self.post(request)
    result = change_post(request)
    return Response.json({ 'error' => result.error }, result.status).no_store unless result.status == 200

    Response.json({ 'id' => result.id }).no_store
  end

  def self.change_post(request)
    form = request.form
    author_id = request.session.fetch('author_id', 0)
    request.operations.posts.change_post(request.params.fetch('id'), author_id,
                                         form.fetch('action', ''), form.fetch('title', ''), form.fetch('body', ''))
  end
  private_class_method :change_post
end
