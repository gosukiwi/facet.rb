module AccountRoute
  def self.get(operations, _params, request)
    id = request.session.fetch("author_id", 0)
    Response.html(RootLayout.render(AccountPanel.render(id)))
  end
end
