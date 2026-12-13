# Repositories

A repository is a Ruby class you write to read and write app data. In the
[posts app](../../examples/posts/README.md), a page asks an [operation](operations.md) for a
post. The operation checks the post ID. The repository runs the query and
returns a `Post` or `nil`.

## Look up a post

Anyone can read a published post. Only the author can read a draft.
[PostsRepository](../../examples/posts/repositories/posts.rb) checks both
conditions in one query.

```ruby
# repositories/posts.rb
require_relative '../models/post.shared'

class PostsRepository
  def initialize(database)
    @db = database
  end

  def find_visible(id, author_id)
    sql = 'SELECT id, title, body, author_id, published FROM posts ' \
          'WHERE id = $1 AND (published = 1 OR author_id = $2)'
    row = @db.execute(sql, [id, author_id]).first
    return nil if row.nil?

    Post.new(row[0].to_i, row[1].to_s, row[2].to_s, row[3].to_i, row[4].to_i == 1)
  end
end
```

Pass values separately in the order of the SQL placeholders. Here, `$1`
is the post ID and `$2` is the reader's author ID. The query returns no
rows if the post is missing or the reader cannot see it.

Each row is an array in the order of the `SELECT` columns. The repository
converts the IDs to integers and the publication flag to a boolean.
The [Post model](../../examples/posts/models/post.shared.rb) keeps the
author ID private and exposes `owned_by?` to callers.

## Pass the repository to an operation

[PostOperations](../../examples/posts/operations/posts.rb) accepts the ID
as a string because it comes from the URL. It rejects invalid IDs before
it calls the repository.

```ruby
# operations/posts.rb
class PostOperations
  def initialize(posts)
    @posts = posts
  end

  def find_post(id, author_id)
    return nil unless id.match?(/\A[1-9][0-9]{0,17}\z/)

    @posts.find_visible(id.to_i, author_id)
  end
end
```

In [application.rb](../../examples/posts/application.rb), build the repository
inside `operations:`. Facet supplies a [database connection](data-and-migrations.md#database-connections)
for each HTTP handler slot and worker. This example shows only the posts
operation.

```ruby
require 'ostruct'
require 'facet/application'
require_relative 'repositories/posts'
require_relative 'operations/posts'

Application = Facet::Application.new(
  operations: lambda { |services|
    posts = PostsRepository.new(services.database)
    OpenStruct.new(posts: PostOperations.new(posts))
  }
)
```

The post detail page reads the author's ID from the session. It uses
`0` for visitors who haven't signed in.

```ruby
author_id = request.session.fetch("author_id", 0)
post = request.operations.posts.find_post(request.params.fetch("id"), author_id)
return nil if post.nil?
```

## Save an account and queue a job together

When welcome mail is enabled, [AccountOperations](../../examples/posts/operations/accounts.rb)
queues a [background job](jobs.md) inside the block it passes to
`AccountsRepository#register`. The job needs the new author's ID.

```ruby
@repository.register(email, salt, hash) do |author_id|
  @jobs.enqueue('authors.welcome', {
    'author_id' => author_id,
    'message_id' => "<#{SecureRandom.hex(16)}@posts.facet.invalid>"
  })
end
```

[AccountsRepository](../../examples/posts/repositories/accounts.rb) runs
the block inside the same transaction as the insert. Here is the part of
`register` that handles a block.

```ruby
@db.transaction do
  id = insert_author(email, salt, password_hash)
  yield id if id != 0
end
```

If the email address already exists, `insert_author` returns `0` and the
repository skips the block. Otherwise, the job queue writes to the same
connection as the repository. If `enqueue` raises, the database rolls back
the author insert too. A worker sends the email after the transaction commits.
