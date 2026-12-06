require_relative "../../infrastructure/database"
require_relative "../../repositories/accounts"
require_relative "../../operations/accounts"
require_relative "../../operations/welcome_mail"
require_relative "../../mailers/posts"

test "welcome mail uses the current author email and the job's message id" do
  database = Infrastructure::Database.open(":memory:")
  database.execute_batch(File.read(File.expand_path("../../migrations/002_accounts.sql", __dir__)))
  repository = AccountsRepository.new(database)
  signup = AccountOperations.new(repository).signup("old@example.org", "correct horse")
  assert_equal "", signup.error
  database.execute("UPDATE authors SET email = $1 WHERE id = $2", ["current@example.org", signup.author_id])
  delivery = Facet::Mail::MemoryDelivery.new
  operation = WelcomeMailOperation.new(repository, mailer: PostsMailer.new(from: "posts@example.org", delivery: delivery))

  operation.call(signup.author_id, "<welcome.42@example.org>")

  assert_equal 1, delivery.messages.length
  mail = delivery.messages.first
  assert_equal "posts@example.org", mail.from
  assert_equal ["current@example.org"], mail.to
  assert_equal "<welcome.42@example.org>", mail.message_id
  assert_equal "Welcome to Posts", mail.subject
  assert_equal "Welcome to Posts! Your author account is ready.", mail.text
  assert_includes mail.html, "<p>Your author account is ready.</p>"
ensure
  database.close if database
end

test "welcome mail for a missing author fails without delivering mail" do
  database = Infrastructure::Database.open(":memory:")
  database.execute_batch(File.read(File.expand_path("../../migrations/002_accounts.sql", __dir__)))
  delivery = Facet::Mail::MemoryDelivery.new
  operation = WelcomeMailOperation.new(AccountsRepository.new(database), mailer: PostsMailer.new(from: "posts@example.org", delivery: delivery))

  error = nil
  begin
    operation.call(42, "<welcome.42@example.org>")
  rescue KeyError => exception
    error = exception.message
  end
  assert_equal "No author for welcome mail", error
  assert_equal [], delivery.messages
ensure
  database.close if database
end
