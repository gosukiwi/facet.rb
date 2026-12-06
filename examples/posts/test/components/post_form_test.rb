# frozen_string_literal: false

require 'nokolexbor'
require_component 'components/post_form.client.rbx'

test "PostForm associates errors with each instance's fields" do
  %w[first second].each do |id|
    form = render(PostForm, action: '/posts', form_id: id,
                            errors: { 'title' => ['Title error'], 'body' => ['Body error'] })
    document = Nokolexbor::DocumentFragment.parse(form.html)
    %w[title body].each do |field|
      input = document.at_css("[name='#{field}']")
      assert_equal "#{id}-#{field}-errors", input['aria-describedby']
      assert_equal "#{field.capitalize} error", document.at_css("##{input['aria-describedby']}").text
    end
  end
end

test 'PostForm renders normalized initial values and character counts' do
  form = render(PostForm, action: '/posts', form_id: 'draft', value: { 'title' => "a\r\nb", 'body' => "a\r\nb\rc" })

  assert_equal 'ab', form.field('Title').value
  assert_equal "a\nb\nc", form.field('Body').value
  assert_equal '2 characters', form.output('Title character count').text
  assert_equal '5 characters', form.output('Body character count').text
end

browser_test 'PostForm fields and instances update independently' do
  first = mount(PostForm, action: '/posts', form_id: 'first', value: { 'title' => 'Seed', 'body' => 'Body' })
  second = mount(PostForm, action: '/posts', form_id: 'second')

  first.field('Title').fill_in('Ruby')
  first.field('Body').fill_in('Hello')
  assert_equal '4 characters', first.output('Title character count').text(wait_for: '4 characters')
  assert_equal '5 characters', first.output('Body character count').text(wait_for: '5 characters')
  assert_equal 'Ruby', first.field('Title').value
  assert_equal 'Hello', first.field('Body').value
  assert_equal '0 characters', second.output('Title character count').text
  assert_equal '0 characters', second.output('Body character count').text
end
