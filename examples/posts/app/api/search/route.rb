module PostSearchRoute
  def self.get(operations, params)
    query = params.fetch("q", "").to_s
    matches = operations.posts.search_posts(query, 10).map do |post|
      {"id" => post.id, "title" => post.title}
    end
    Response.json(matches).no_store
  end
end
