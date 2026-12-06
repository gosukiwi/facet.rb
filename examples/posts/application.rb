# frozen_string_literal: true

require 'ostruct'
require 'facet/application'
require 'facet/jobs'
require 'facet/database'
require 'facet/mail/configuration'
require_relative 'repositories/posts'
require_relative 'operations/posts'
require_relative 'repositories/accounts'
require_relative 'operations/accounts'
require_relative 'repositories/sessions'
require_relative 'repositories/rate_limits'

POSTS_ENVIRONMENT = Facet::Environment.new

Application = Facet::Application.new(
  database: lambda { |_build, _args|
    Facet::Database.from_env(environment: POSTS_ENVIRONMENT, sqlite_synchronous_key: 'POSTS_SQLITE_SYNCHRONOUS')
  },
  jobs: { 'authors.welcome' => lambda { |operations, args|
    operations.accounts.send_welcome_mail(args.fetch('author_id'), args.fetch('message_id'))
  } },
  operations: lambda { |services|
    database = services.database
    OpenStruct.new(
      accounts: AccountOperations.new(
        AccountsRepository.new(database),
        jobs: services.jobs,
        mailer: Facet::Mail.from_env(environment: POSTS_ENVIRONMENT, prefix: 'POSTS_MAIL_', smtp_prefix: 'POSTS_SMTP_')
      ),
      posts: PostOperations.new(PostsRepository.new(database))
    )
  },
  session: ->(services) { Facet::SessionConfig.new(PostsSessionStore.new(services.database), 14 * 24 * 60 * 60) },
  rate_limit_store: ->(services) { PostsRateLimitStore.new(services.database) }
)
