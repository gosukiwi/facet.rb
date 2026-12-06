module AccountRoute
  def self.get(request)
    id = request.session.fetch("author_id", 0)
    Response.html(RootLayout.render(AccountPanel.render(id), request))
  end
end
