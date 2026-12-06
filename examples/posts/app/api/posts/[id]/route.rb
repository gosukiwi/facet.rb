# frozen_string_literal: false

# Handles API requests for an individual post.
module PostAPIRoute
  def self.get(request)
    author_id = request.session.fetch('author_id', 0)
    post = request.operations.posts.find_post(request.params.fetch('id'), author_id)
    return Response.json({ 'error' => 'Not found' }, 404).no_store if post.nil?

    Response.json({ 'id' => post.id, 'title' => post.title, 'body' => post.body,
                    'published' => post.published }).no_store
  end

  def self.post(request)
    form = request.form
    author_id = request.session.fetch('author_id', 0)
    result = request.operations.posts.change_post(request.params.fetch('id'), author_id,
                                                  form.fetch('action', ''), form.fetch('title', ''),
                                                  form.fetch('body', ''))
    return Response.json({ 'error' => result.error }, result.status).no_store unless result.status == 200

    Response.json({ 'id' => result.id }).no_store
  end
end
