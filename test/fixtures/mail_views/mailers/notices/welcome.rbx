require_relative "greeting.rbx"

module WelcomeMail
  def self.render(name)
    <div><MailGreeting name={name} /></div>
  end
end
