require_relative "../../components/account_form.rbx"

module SignupPage
  def self.render(_request)
    AccountForm.render(Facet.path("/signup"), "Create account", "new-password", "", "")
  end
end
