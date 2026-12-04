module AccountRoute
  def self.get(operations, _params, request)
    id = operations.accounts.author_id(request.cookie("session"))
    Response.html(RootLayout.render(AccountPanel.render(id)))
  end
end
