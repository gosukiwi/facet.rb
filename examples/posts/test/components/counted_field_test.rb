require_component "components/counted_field.client.rbx"

test "CountedField renders its initial value and character count" do
  title = render(CountedField, name: "title", caption: "Title", value: "asd")

  assert_equal "asd", title.field("Title").value
  assert_equal "3 characters", title.output.text
end
