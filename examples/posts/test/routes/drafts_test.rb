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
