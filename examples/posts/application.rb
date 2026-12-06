require "ostruct"
require "facet/application"
require "facet/jobs"
require_relative "infrastructure/database"
require_relative "infrastructure/welcome_mail"
require_relative "repositories/posts"
require_relative "operations/posts"
require_relative "repositories/accounts"
require_relative "operations/accounts"
require_relative "operations/welcome_mail"
require_relative "repositories/sessions"
require_relative "jobs/welcome_mail"

module Posts
  def self.operations(services)
    database = services.database
    accounts = AccountsRepository.new(database)
    mode = Infrastructure::WelcomeMail.mode
    welcome_mail = Infrastructure::WelcomeMail.operation(accounts, mode) if services.role == :worker
    OpenStruct.new(accounts: AccountOperations.new(accounts, welcome_jobs: mode == "off" ? nil : services.jobs),
                   posts: PostOperations.new(PostsRepository.new(database)),
                   session_store: PostsSessionStore.new(database),
                   welcome_mail: welcome_mail)
  end
end

Application = Facet::Application.new(
  database: ->(build, args) { Infrastructure::Database.for_application(build, args) },
  jobs: {"authors.welcome" => ->(operations, args) { WelcomeMailJob.call(operations, args) }},
  operations: ->(services) { Posts.operations(services) },
  session: ->(operations) { Facet::SessionConfig.new(operations.session_store, 14 * 24 * 60 * 60) }
)
