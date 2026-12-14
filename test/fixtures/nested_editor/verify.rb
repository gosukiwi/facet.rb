require "tmpdir"
require "uri"
require_relative "../../../framework/test_web_driver"

class FixtureDriver < Facet::TestWebDriver
  def click(element)
    command("element/#{element}/click", {})
  end
end

origin = ARGV.fetch(0, "http://127.0.0.1:3000")

def wait_for_snapshot(driver, label, timeout: 15)
  deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
  loop do
    value = snapshot(driver)
    return value if value && yield(value)
    raise "Timed out waiting for #{label}; last snapshot: #{value.inspect}" if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
    sleep 0.05
  end
end

def snapshot(driver)
  driver.evaluate(<<~JS)
    const input = document.querySelector('#editor');
    if (!input) return null;
    const details = document.querySelector('#server-children');
    return {value: input.value, focused: document.activeElement === input,
      start: input.selectionStart, end: input.selectionEnd,
      text: document.querySelector('#text').textContent,
      ready: document.querySelector('#ready').textContent === 'true',
      mount: Number(document.querySelector('#mount').textContent),
      details: details && details.innerHTML,
      renders: Number(document.querySelector('#renders').textContent)};
  JS
end

def assert(condition, message)
  raise message unless condition
end

Dir.mktmpdir("nested-editor-driver") do |workspace|
  driver = FixtureDriver.new(workspace)
  begin
    driver.start
    driver.navigate(origin)
    initial = wait_for_snapshot(driver, "child mount") { |s| s.fetch("mount") > 0 && s.fetch("ready") }
    assert(initial.fetch("value") == "Initial text", "Unexpected initial state: #{initial}")
    details = "<strong>Server &lt;em&gt;details&lt;/em&gt; &amp; notes</strong>"
    assert(initial.fetch("details") == details, "Unexpected server children: #{initial}")
    driver.fill_in(driver.elements("#editor").fetch(0), "Edited text")
    wait_for_snapshot(driver, "edited value") { |s| s.fetch("value") == "Edited text" && s.fetch("text") == "Edited text" && s.fetch("focused") }
    driver.evaluate("document.querySelector('#editor').setSelectionRange(3, 3)")
    before = snapshot(driver)
    assert(before.fetch("focused") && before.fetch("start") == 3 && before.fetch("end") == 3, "Caret precondition failed: #{before}")
    driver.click(driver.elements("#rerender").fetch(0))
    after = wait_for_snapshot(driver, "parent re-render") { |s| s.fetch("renders") > before.fetch("renders") }
    %w[value text focused start end mount details].each do |key|
      assert(after.fetch(key) == before.fetch(key), "#{key} changed after parent re-render: #{before} -> #{after}")
    end
    driver.click(driver.elements("#toggle-details").fetch(0))
    hidden = wait_for_snapshot(driver, "hidden server children") { |s| s.fetch("details").nil? }
    driver.click(driver.elements("#toggle-details").fetch(0))
    restored = wait_for_snapshot(driver, "restored server children") { |s| s.fetch("details") == details }
    [hidden, restored].each do |current|
      %w[value text mount].each do |key|
        assert(current.fetch(key) == before.fetch(key), "#{key} changed after toggling details: #{before} -> #{current}")
      end
    end
    puts "PASS: toggling paired server children preserves their markup and escaping, and keeps the edited child"
    driver.click(driver.elements("#advance").fetch(0))
    replacement = wait_for_snapshot(driver, "child replacement") { |s| s.fetch("mount") > before.fetch("mount") }
    assert(replacement.fetch("value") == "Next text" && replacement.fetch("text") == "Next text", "Unexpected replacement state: #{replacement}")
    puts "PASS: edited state, focus, caret and mount survive matching props; changed props replace child"

    driver.navigate(URI.join(origin, "/?large=1").to_s)
    error = driver.evaluate(<<~JS, async: true)
      const done = arguments[arguments.length - 1];
      import('/assets/facet.js')
        .then(({ componentsReady }) => componentsReady(document.querySelector('main')))
        .then(() => {
          if (document.querySelector('#ready').textContent !== 'true') throw new Error('Parent did not mount');
          const details = document.querySelector('#server-children strong').textContent;
          if (details !== 'Server <em>details</em> & notes' + 'é'.repeat(32769)) throw new Error('Large server children changed');
        })
        .then(() => done(null), error => done(String(error)));
    JS
    assert(error.nil?, "Large paired children did not mount: #{error}")
    puts "PASS: paired server children over 64 KiB mount with their UTF-8 text intact"
  ensure
    driver.close
  end
end
