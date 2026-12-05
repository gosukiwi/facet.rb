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
