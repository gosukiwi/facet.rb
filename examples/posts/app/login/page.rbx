require_relative "../../components/account_form.rbx"

module LoginPage
  def self.render(_request)
    AccountForm.render(Facet.path("/login"), "Sign in", "current-password", "", "")
  end
end
