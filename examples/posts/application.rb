require_relative "repositories/posts"
require_relative "operations/posts"

module Application
  def self.operations(build, args)
    database = args.fetch(0, File.join(build, "prototype-posts.sqlite3"))
    PostOperations.new(PostsRepository.new(database))
  end
end
