require_component "components/post_form.client.rbx"

test "PostForm renders normalized initial values and character counts" do
  form = render(PostForm, value: {"title" => "a\r\nb", "body" => "a\r\nb\rc"})

  assert_equal "ab", form.field("Title").value
  assert_equal "a\nb\nc", form.field("Body").value
  assert_equal "2 characters", form.output("Title character count").text
  assert_equal "5 characters", form.output("Body character count").text
end

browser_test "PostForm fields and instances update independently" do
  first = mount(PostForm, value: {"title" => "Seed", "body" => "Body"})
  second = mount(PostForm)

  first.field("Title").fill_in("Ruby")
  first.field("Body").fill_in("Hello")
  assert_equal "4 characters", first.output("Title character count").text(wait_for: "4 characters")
  assert_equal "5 characters", first.output("Body character count").text(wait_for: "5 characters")
  assert_equal "Ruby", first.field("Title").value
  assert_equal "Hello", first.field("Body").value
  assert_equal "0 characters", second.output("Title character count").text
  assert_equal "0 characters", second.output("Body character count").text
end
