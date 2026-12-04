require_relative "../../components/account_form.rbx"

module SignupPage
  def self.render(_operations, _params)
    AccountForm.render("/signup", "Create account", "new-password", "", "")
  end
end
