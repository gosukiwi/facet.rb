require_relative "../../components/account_form.rbx"

module SignupPage
  def self.render(_request)
    AccountForm.render(action: Facet.path("/signup"), label: "Create account", autocomplete: "new-password", email: "", error: "")
  end
end
