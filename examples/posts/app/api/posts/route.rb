# frozen_string_literal: true

require_relative '../../require_sign_in'

# Handles API requests to list and create posts.
module PostsRoute
  SETTINGS = { middleware: { require_sign_in: :post } }.freeze

  def self.require_sign_in(request)
    RequireSignIn.call(request, json: true)
  end

  def self.get(request)
    posts = request.operations.posts.list_posts.map do |post|
      { 'id' => post.id, 'title' => post.title, 'body' => post.body }
    end
    Response.json(posts).no_store
  end

  def self.post(request)
    form = request.form
    author_id = request.session.fetch('author_id', 0)
    result = request.operations.posts.create_draft(author_id, form.fetch('title', ''),
                                                   form.fetch('body', ''))
    return Response.json({ 'error' => result.error }, result.status).no_store unless result.status == 201

    Response.json({ 'id' => result.id }, 201).no_store
  end
end
