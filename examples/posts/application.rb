require "ostruct"
require_relative "infrastructure/database"
require_relative "repositories/posts"
require_relative "operations/posts"

require_relative "repositories/accounts"
require_relative "operations/accounts"
require_relative "operations/session_cookie"

module Application
  def self.operations(build, args)
    path = if ENV.fetch("FACET_ENV", "") == "production"
      ENV.fetch("FACET_DATABASE")
    else
      args.fetch(0, ENV.fetch("FACET_DATABASE", File.join(build, "app.sqlite3")))
    end
    operations_for_database(path)
  end

  def self.operations_for_database(path)
    raise "FACET_DATABASE must name a database" if path.empty?
    database = Infrastructure::Database.open(path)
    OpenStruct.new(accounts: AccountOperations.new(AccountsRepository.new(database)),
                   posts: PostOperations.new(PostsRepository.new(database)))
  end
end
