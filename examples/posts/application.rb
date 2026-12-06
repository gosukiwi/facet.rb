require "ostruct"
require "facet/application"
require "facet/jobs"
require_relative "infrastructure/database"
require "facet/mail/configuration"
require_relative "repositories/posts"
require_relative "operations/posts"
require_relative "repositories/accounts"
require_relative "operations/accounts"
require_relative "repositories/sessions"

POSTS_ENVIRONMENT = Facet::Environment.new

Application = Facet::Application.new(
  database: ->(_build, _args) { Infrastructure::Database.open(POSTS_ENVIRONMENT.fetch("FACET_DATABASE"), environment: POSTS_ENVIRONMENT) },
  jobs: {"authors.welcome" => ->(operations, args) { operations.accounts.send_welcome_mail(args.fetch("author_id"), args.fetch("message_id")) }},
  operations: ->(services) {
    database = services.database
    OpenStruct.new(
      accounts: AccountOperations.new(
        AccountsRepository.new(database),
        jobs: services.jobs,
        mailer: Facet::Mail.from_env(environment: POSTS_ENVIRONMENT, prefix: "POSTS_MAIL_", smtp_prefix: "POSTS_SMTP_")
      ),
      posts: PostOperations.new(PostsRepository.new(database))
    )
  },
  session: ->(services) { Facet::SessionConfig.new(PostsSessionStore.new(services.database), 14 * 24 * 60 * 60) }
)
