# frozen_string_literal: false

# Exercises draft validation and focus after enhanced form submissions.
module PostsHTTPBrowserValidation
  private

  def assert_blank_draft_fields
    [[' ', 'Draft body', 'title'], ['Draft title', ' ', 'body']].each do |title, body, field|
      fill_draft(title, body)
      assert_body_count(body.length, 'Form did not mount')
      @driver.evaluate(%q{document.querySelector('[name="title"]').focus()}) if field == 'body'
      submit_draft
      assert_blank_error(field)
      assert_equal [title, body, field], draft_values_and_focus
    end
  end

  def assert_blank_error(field)
    condition = 'document.querySelector("#draft-" + arguments[0] + "-errors").textContent' \
                '.includes("Enter a " + arguments[0] + ".")'
    assert browser_wait(@driver, condition, field), 'Validation error did not appear'
  end

  def draft_values_and_focus
    @driver.evaluate(<<~JS)
      return [document.querySelector('[name="title"]').value,
              document.querySelector('[name="body"]').value,
              document.activeElement.name];
    JS
  end

  def assert_multiple_validation_errors
    title = 'x' * 121
    body = ' '
    fill_draft(title, body)
    assert_body_count(1, 'Form did not mount')
    @driver.evaluate(%q{document.querySelector('[name="body"]').focus()})
    submit_draft
    condition = %q{document.querySelector('#draft-body-errors')?.textContent.includes("Enter a body.")}
    assert browser_wait(@driver, condition), 'Validation errors did not appear'
    assert_equal [title, body, 'title'], draft_values_and_focus
    assert_equal [['true', 'Use at most 120 characters for the title.'], ['true', 'Enter a body.']], field_errors
  end

  def field_errors
    @driver.evaluate(<<~JS)
      return ["title", "body"].map(name => {
        const field = document.querySelector(`[name="${name}"]`);
        const error = document.getElementById(field.getAttribute("aria-describedby"));
        return [field.getAttribute("aria-invalid"), error && error.textContent];
      });
    JS
  end

  def assert_failed_submission_after_logout
    assert_equal 200, logout_in_browser
    @driver.fill_in(@driver.elements('[name="title"]').first, 'Valid title')
    valid_body = 'Valid body'
    @driver.fill_in(@driver.elements('[name="body"]').first, valid_body)
    assert_body_count(valid_body.length, 'Form did not update')
    submit_draft
    assert_submission_error
    assert_equal [['false', ''], ['false', '']], cleared_field_errors
  end

  def logout_in_browser
    @driver.evaluate(<<~JS, async: true)
      const done = arguments[arguments.length - 1];
      fetch('/logout', {method: 'POST', headers: {'Content-Type': 'application/x-www-form-urlencoded'}, body: ''})
        .then(response => done(response.status));
    JS
  end

  def assert_submission_error
    condition = "document.querySelector('form[action=\"/posts\"] [role=\"alert\"]').textContent" \
                '.includes("Could not submit the post.")'
    assert browser_wait(@driver, condition), 'Submission failure did not appear'
  end

  def cleared_field_errors
    @driver.evaluate(<<~JS)
      return ["title", "body"].map(name => {
        const field = document.querySelector(`[name="${name}"]`);
        return [field.getAttribute("aria-invalid"), document.getElementById(field.getAttribute("aria-describedby")).textContent];
      });
    JS
  end
end
