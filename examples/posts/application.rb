require "ostruct"
require_relative "infrastructure/database"
require_relative "repositories/posts"
require_relative "operations/posts"

require_relative "repositories/accounts"
require_relative "operations/accounts"
require_relative "repositories/sessions"

module Application
  def self.database(build, args)
    path = args.first
    if path.nil?
      path = ENV.fetch("FACET_ENV", "") == "production" ? ENV.fetch("FACET_DATABASE") : ENV.fetch("FACET_DATABASE", File.join(build, "app.sqlite3"))
    end
    raise "FACET_DATABASE must name a database" if path.empty?

    Infrastructure::Database.open(path)
  end

  def self.operations(build, args)
    database = self.database(build, ENV.fetch("FACET_ENV", "") == "production" ? [] : args)
    operations_for_database(database)
  end

  def self.session_config(operations)
    Facet::SessionConfig.new(operations.session_store, 14 * 24 * 60 * 60)
  end

  def self.operations_for_database(database)
    OpenStruct.new(accounts: AccountOperations.new(AccountsRepository.new(database)),
                   posts: PostOperations.new(PostsRepository.new(database)),
                   session_store: PostsSessionStore.new(database))
  end
end
