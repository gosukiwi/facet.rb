require_component "search_field.rbx"

test "render exposes the server's escaped field value and output" do
  field = render(SearchField, "rock & roll")

  assert_includes field.html, "rock &amp; roll"
  assert_equal "rock & roll", field.field("Search").value
  assert_equal "rock & roll", field.field("Notes").value
  assert_equal "rock & roll", field.output("Current query").text
end
