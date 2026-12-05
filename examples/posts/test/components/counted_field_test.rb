require_component "components/counted_field.client.rbx"

test "CountedField renders its initial value and character count" do
  title = render(CountedField, name: "title", caption: "Title", value: "asd")

  assert_equal "asd", title.field("Title").value
  assert_equal "3 characters", title.output.text
end

browser_test "CountedField instances update independently" do
  title = mount(CountedField, name: "title", caption: "Title")
  body = mount(CountedField, name: "body", caption: "Body", multiline: true)

  title.field("Title").fill_in("Ruby")

  assert_equal "4 characters", title.output.text(wait_for: "4 characters")
  assert_equal "0 characters", body.output.text

  title.field("Title").fill_in("")
  assert_equal "0 characters", title.output.text(wait_for: "0 characters")
end
