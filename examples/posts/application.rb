require "ostruct"
require "facet/jobs"

# Spinel needs the SMTP class definitions and aliases during startup.
require "facet/mail/smtp" if RUBY_ENGINE == "spinel"
require_relative "infrastructure/database"
require_relative "repositories/posts"
require_relative "operations/posts"

require_relative "repositories/accounts"
require_relative "operations/accounts"
require_relative "operations/welcome_mail"
require_relative "repositories/sessions"

module Application
  #: (String, Array[String]) -> untyped
  def self.database(build, args)
    production = ENV["FACET_ENV"] == "production"
    path = args.first unless production && ENV["FACET_WORKER"] == "1"
    if path.nil?
      path = production ? ENV.fetch("FACET_DATABASE") : ENV.fetch("FACET_DATABASE", File.join(build, "app.sqlite3"))
    end
    raise "FACET_DATABASE must name a database" if path.empty?

    Infrastructure::Database.open(path)
  end

  #: (String, Array[String]) -> untyped
  def self.operations(build, args)
    operations_for_database(database(build, args))
  end

  def self.session_config(operations)
    Facet::SessionConfig.new(operations.session_store, 14 * 24 * 60 * 60)
  end

  def self.jobs
    {"authors.welcome" => ->(operations, args) {
      operation = operations.welcome_mail
      raise "Welcome mail delivery is disabled" unless operation

      operation.call(args.fetch("author_id"), args.fetch("message_id"))
    }}
  end

  def self.operations_for_database(database)
    accounts = AccountsRepository.new(database)
    welcome_mail = welcome_mail_operation(accounts)
    welcome_jobs = Facet::Jobs::Queue.new(database, jobs) if welcome_mail
    OpenStruct.new(accounts: AccountOperations.new(accounts, welcome_jobs: welcome_jobs),
                   posts: PostOperations.new(PostsRepository.new(database)),
                   session_store: PostsSessionStore.new(database),
                   welcome_mail: welcome_mail)
  end

  def self.welcome_mail_operation(accounts)
    mode = ENV.fetch("POSTS_WELCOME_MAIL", "off")
    delivery = case mode
    when "off"
      return nil
    when "preview"
      directory = ENV.fetch("POSTS_WELCOME_PREVIEW_DIR")
      raise ArgumentError, "POSTS_WELCOME_PREVIEW_DIR must name a directory" if directory.empty?

      Facet::Mail::FileDelivery.new(directory)
    when "smtp"
      smtp_delivery
    else
      raise ArgumentError, "POSTS_WELCOME_MAIL must be off, preview, or smtp"
    end
    from = ENV.fetch("POSTS_WELCOME_FROM")
    unless Facet::Mail::Message.valid_address?(from)
      raise ArgumentError, "POSTS_WELCOME_FROM must be a bare ASCII email address"
    end

    WelcomeMailOperation.new(accounts, from: from, delivery: delivery)
  end

  def self.smtp_delivery
    require "facet/mail/smtp" unless RUBY_ENGINE == "spinel"

    port = ENV["POSTS_SMTP_PORT"]
    Facet::Mail::SMTPDelivery.new(
      host: ENV.fetch("POSTS_SMTP_HOST"),
      port: port && Integer(port, 10),
      mode: ENV.fetch("POSTS_SMTP_MODE", "starttls").to_sym,
      username: ENV["POSTS_SMTP_USERNAME"],
      password: ENV["POSTS_SMTP_PASSWORD"],
      ca_file: ENV["POSTS_SMTP_CA_FILE"]
    )
  end
  private_class_method :welcome_mail_operation, :smtp_delivery
end
