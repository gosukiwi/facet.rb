class WelcomeMailOperation
  def self.perform(operations, args)
    operation = operations.welcome_mail
    raise "Welcome mail delivery is disabled" unless operation

    operation.call(args.fetch("author_id"), args.fetch("message_id"))
  end

  def initialize(accounts, mailer:)
    @accounts = accounts
    @mailer = mailer
  end

  def call(author_id, message_id)
    email = @accounts.email_for(author_id)
    raise KeyError, "No author for welcome mail" unless email

    @mailer.deliver(to: email, subject: "Welcome to Posts",
                    text: "Welcome to Posts! Your author account is ready.",
                    html: WelcomeMail.render.markup, message_id: message_id)
  end
end
