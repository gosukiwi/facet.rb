# frozen_string_literal: false

# Waits for asynchronous conditions in browser integration tests.
module PostsHTTPBrowser
  private

  def with_signed_in_browser(email)
    with_database do |database|
      start_test_browser(database)
      sign_up_in_browser(email)
      yield
    ensure
      @driver&.close
      stop_server(verify: false)
    end
  end

  def start_test_browser(database)
    @database = database
    migrate_database
    start_server(loopback: true)
    @driver = Facet::TestWebDriver.new(File.dirname(database)).start
  end

  def sign_up_in_browser(email)
    @driver.navigate("#{@origin}/signup")
    @driver.fill_in(@driver.elements('[name="email"]').first, email)
    @driver.fill_in(@driver.elements('[name="password"]').first, 'correct horse')
    @driver.evaluate('document.querySelector("form button").click()')
    assert browser_wait(@driver, 'location.pathname === "/account"'), 'Signup did not complete'
  end

  def fill_draft(title, body)
    @driver.navigate("#{@origin}/posts/mine")
    @driver.fill_in(@driver.elements('[name="title"]').first, title)
    @driver.fill_in(@driver.elements('[name="body"]').first, body)
  end

  def submit_draft
    @driver.evaluate(%q{document.querySelector('form[action="/posts"] button[type="submit"]').click()})
  end

  def assert_body_count(length, message)
    condition = <<~JS.chomp
      document.querySelector('[aria-label="Body character count"]').textContent.startsWith(arguments[0] + " ")
    JS
    assert browser_wait(@driver, condition, length), message
  end

  def browser_wait(driver, condition, *args)
    driver.evaluate(browser_wait_script(condition), *args, async: true)
  end

  def browser_wait_script(condition)
    <<~JS
      const args = arguments;
      const done = args[args.length - 1];
      const deadline = Date.now() + 5000;
      function poll() {
        if ((function() { return #{condition}; }).apply(null, args)) return done(true);
        if (Date.now() >= deadline) return done(false);
        setTimeout(poll, 25);
      }
      poll();
    JS
  end
end
