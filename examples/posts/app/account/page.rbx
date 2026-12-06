require_relative "../../components/account_panel.rbx"

module AccountPage
  def self.render(request)
    author_id = request.session.fetch("author_id", 0)
    AccountPanel.render(author_id: author_id)
  end
end
