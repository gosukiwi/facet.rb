require "nokolexbor"

test "a draft is visible to its author" do
  author = browser_session
  guest = browser_session

  signup = author.post("/signup", form: {"email" => "author@example.org", "password" => "correct horse"})
  assert_equal 303, signup.status

  draft = author.post("/posts", form: {"title" => "Private draft", "body" => "Draft body"}, accept: :json)
  assert_equal 201, draft.status
  id = draft.json.fetch("id")

  detail = author.get("/posts/#{id}")
  assert_equal 200, detail.status
  assert_includes detail.body, "Draft body"
  assert_equal 404, guest.get("/posts/#{id}").status
end

test "enhanced draft validation identifies the first invalid field" do
  author = browser_session
  author.post("/signup", form: {"email" => "validation@example.org", "password" => "correct horse"})

  empty = "Enter a title and body."
  long = "Use at most 120 characters for the title and 4,000 for the body."
  [[" ", "body", "title", empty], ["title", " ", "body", empty], [" ", " ", "title", empty], ["x" * 121, " ", "title", long], ["title", "x" * 4001, "body", long]].each do |title, body, field, error|
    response = author.post("/posts", form: {"title" => title, "body" => body}, accept: :json)
    assert_equal 422, response.status
    assert_equal field, response.json.fetch("field")
    assert_equal error, response.json.fetch("error")
  end
end

test "native draft validation retains submitted values" do
  author = browser_session
  author.post("/signup", form: {"email" => "native@example.org", "password" => "correct horse"})
  title = "x" * 121
  body = "Retained body"

  response = author.post("/posts", form: {"title" => title, "body" => body})
  assert_equal 422, response.status
  assert_includes response.body, "Use at most 120 characters"
  document = Nokolexbor::HTML(response.body)
  assert_equal title, document.at_css('input[name="title"]')["value"]
  assert_equal body, document.at_css('textarea[name="body"]').text
end

test "anonymous enhanced draft creation returns its existing error response" do
  response = browser_session.post("/posts", form: {"title" => "Title", "body" => "Body"}, accept: :json)
  assert_equal 401, response.status
  assert_equal({"error" => "Sign in to create a draft."}, response.json)
end

test "API draft validation keeps its error response shape" do
  author = browser_session
  author.post("/signup", form: {"email" => "api@example.org", "password" => "correct horse"})
  response = author.post("/api/posts", form: {"title" => " ", "body" => "Body"}, accept: :json)
  assert_equal 422, response.status
  assert_equal({"error" => "Enter a title and body."}, response.json)
end

test "native draft validation prioritizes missing values over length" do
  author = browser_session
  author.post("/signup", form: {"email" => "native-mixed@example.org", "password" => "correct horse"})
  response = author.post("/posts", form: {"title" => "x" * 121, "body" => " "})
  assert_equal 422, response.status
  assert_includes response.body, "Enter a title and body."
end

test "API draft validation prioritizes missing values over length" do
  author = browser_session
  author.post("/signup", form: {"email" => "api-mixed@example.org", "password" => "correct horse"})
  response = author.post("/api/posts", form: {"title" => "x" * 121, "body" => " "})
  assert_equal 422, response.status
  assert_equal({"error" => "Enter a title and body."}, response.json)
end

test "editing a draft prioritizes missing values over length" do
  author = browser_session
  author.post("/signup", form: {"email" => "edit-mixed@example.org", "password" => "correct horse"})
  draft = author.post("/posts", form: {"title" => "Title", "body" => "Body"}, accept: :json)
  id = draft.json.fetch("id")
  response = author.post("/posts/#{id}", form: {"action" => "edit", "title" => "x" * 121, "body" => " "})
  assert_equal 422, response.status
  assert_includes response.body, "Enter a title and body."
end
