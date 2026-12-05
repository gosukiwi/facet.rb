require "facet/mail"

class WelcomeMailOperation
  def initialize(accounts, from:, delivery:)
    @accounts = accounts
    @from = from
    @delivery = delivery
  end

  def call(author_id, message_id)
    email = @accounts.email_for(author_id)
    raise KeyError, "No author for welcome mail" unless email

    @delivery.deliver(Facet::Mail::Message.new(
      from: @from,
      to: email,
      subject: "Welcome to Posts",
      text: "Welcome to Posts! Your author account is ready.",
      html: WelcomeMail.render.markup,
      message_id: message_id
    ))
  end
end
