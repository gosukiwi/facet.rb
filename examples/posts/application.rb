require "ostruct"
require_relative "infrastructure/database"
require_relative "repositories/posts"
require_relative "operations/posts"

module Application
  def self.operations(_build, args)
    path = args.fetch(0, File.join(__dir__, "build/prototype-posts.sqlite3"))
    database = Infrastructure::Database.open(path)
    OpenStruct.new(posts: PostOperations.new(PostsRepository.new(database)))
  end
end
