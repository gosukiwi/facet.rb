require "ostruct"
require_relative "infrastructure/database"
require_relative "repositories/posts"
require_relative "operations/posts"

require_relative "repositories/accounts"
require_relative "operations/accounts"
require_relative "operations/session_cookie"

module Application
  def self.operations(build, args)
    path = args.fetch(0, File.join(build, "app.sqlite3"))
    database = Infrastructure::Database.open(path)
    OpenStruct.new(accounts: AccountOperations.new(AccountsRepository.new(database)),
                   posts: PostOperations.new(PostsRepository.new(database)))
  end
end
