require "facet/mail"

class SendWelcome
  def initialize(delivery)
    @delivery = delivery
  end

  def call(name)
    @delivery.deliver(Facet::Mail::Message.new(
      from: "hello@example.org",
      to: "reader@example.org",
      subject: "Welcome",
      text: "Hello #{name}",
      html: WelcomeMail.render(name).markup
    ))
  end
end
