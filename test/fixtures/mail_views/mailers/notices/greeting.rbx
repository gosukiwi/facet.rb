module MailGreeting
  def self.render(name:)
    <p title={name}>Hello {name}</p>
  end
end
