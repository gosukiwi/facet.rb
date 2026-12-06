module WelcomeMailJob
  def self.call(operations, args)
    operation = operations.welcome_mail
    raise "Welcome mail delivery is disabled" unless operation

    operation.call(args.fetch("author_id"), args.fetch("message_id"))
  end
end
