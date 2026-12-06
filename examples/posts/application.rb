require "ostruct"
require "facet/application"
require "facet/jobs"
require_relative "infrastructure/database"
require_relative "infrastructure/mail_delivery"
require_relative "repositories/posts"
require_relative "operations/posts"
require_relative "repositories/accounts"
require_relative "operations/accounts"
require_relative "repositories/sessions"

module Posts
  def self.operations(services)
    database = services.database
    accounts = AccountsRepository.new(database)
    mode = Infrastructure::MailDelivery.mode
    if services.role == :worker && mode != "off"
      delivery = Infrastructure::MailDelivery.build(mode)
      mailer = Facet::Mail::Mailer.new(from: Infrastructure::MailDelivery.sender, delivery: delivery)
    end
    OpenStruct.new(accounts: AccountOperations.new(accounts, welcome_jobs: mode == "off" ? nil : services.jobs, mailer: mailer),
                   posts: PostOperations.new(PostsRepository.new(database)),
                   session_store: PostsSessionStore.new(database))
  end
end

Application = Facet::Application.new(
  database: ->(build, args) { Infrastructure::Database.for_application(build, args) },
  jobs: {"authors.welcome" => ->(operations, args) { operations.accounts.send_welcome_mail(args.fetch("author_id"), args.fetch("message_id")) }},
  operations: ->(services) { Posts.operations(services) },
  session: ->(operations) { Facet::SessionConfig.new(operations.session_store, 14 * 24 * 60 * 60) }
)
