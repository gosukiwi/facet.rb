# frozen_string_literal: false

# Waits for asynchronous conditions in browser integration tests.
module PostsHTTPBrowser
  private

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
