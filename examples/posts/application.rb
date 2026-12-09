# frozen_string_literal: true

require 'ostruct'
require 'facet/application'
require 'facet/jobs'
require_relative 'repositories/posts'
require_relative 'operations/posts'
require_relative 'repositories/accounts'
require_relative 'operations/accounts'

mail_mode = case ENV['FACET_ENV']
            when 'production' then :smtp
            when 'test' then :off
            else :preview
            end

Application = Facet::Application.new(
  mail: { mode: mail_mode, from: 'posts@example.org', preview_dir: 'tmp/welcome-mail' },
  jobs: { 'authors.welcome' => lambda { |operations, args|
    operations.accounts.send_welcome_mail(args.fetch('author_id'), args.fetch('message_id'))
  } },
  operations: lambda { |services|
    database = services.database
    OpenStruct.new(
      accounts: AccountOperations.new(repository: AccountsRepository.new(database),
                                      jobs: services.jobs, mailer: services.mailer),
      posts: PostOperations.new(PostsRepository.new(database))
    )
  },
  session: 14 * 24 * 60 * 60,
  rate_limit_store: :sql
)
