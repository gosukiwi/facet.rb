require "tmpdir"
require "uri"
require_relative "../../../framework/test_web_driver"

class FixtureDriver < Facet::TestWebDriver
  def click(element)
    command("element/#{element}/click", {})
  end
end

origin = ARGV.fetch(0, "http://127.0.0.1:3000")

def wait_for_snapshot(driver, label, timeout: 15, read: method(:snapshot))
  deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
  loop do
    value = read.call(driver)
    return value if value && yield(value)
    raise "Timed out waiting for #{label}; last snapshot: #{value.inspect}" if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
    sleep 0.05
  end
end

def nested_snapshot(driver)
  driver.evaluate(<<~JS)
    function panel(selector) {
      const root = document.querySelector(selector);
      if (!root) return null;
      return {ready: root.dataset.ready === 'true', count: Number(root.querySelector(':scope > output').textContent),
              text: root.querySelector(':scope > .content > p')?.textContent ?? null};
    }
    return {tree: panel('[data-panel="tree"]'), visible: panel('[data-panel="visible"]'),
            left: panel('#left > section'), right: panel('#right > section'),
            hidden: panel('[data-panel="hidden"]'), revealed: panel('[data-panel="hidden"] > .content > section'),
            other: panel('[data-panel="other child"]')};
  JS
end

def verify_nested(driver, origin)
  driver.navigate(URI.join(origin, '/?nested=1').to_s)
  caption = 'Server <em>details</em> & notes — é 🍏'
  read = method(:nested_snapshot)
  initial = wait_for_snapshot(driver, 'nested panels to mount', read: read) do |state|
    %w[tree visible left right hidden other].all? { |name| state.dig(name, 'ready') }
  end
  assert(initial.values_at('left', 'right').all? { |panel| panel.fetch('text') == caption }, "Unexpected nested markup: #{initial}")
  assert(initial['revealed'].nil? && initial.dig('other', 'text') == 'Other tree', "Unexpected initial visibility or separate tree: #{initial}")

  driver.click(driver.elements('#left .rerender').fetch(0))
  wait_for_snapshot(driver, 'left twin increment', read: read) { |s| s.dig('left', 'count') == 1 }
  driver.click(driver.elements('[data-panel="visible"] > .rerender').fetch(0))
  driver.click(driver.elements('[data-panel="tree"] > .rerender').fetch(0))
  rerendered = wait_for_snapshot(driver, 'ancestor rerenders', read: read) do |s|
    s.dig('tree', 'count') == 1 && s.dig('visible', 'count') == 1
  end
  assert(rerendered.dig('left', 'count') == 1 && rerendered.dig('right', 'count') == 0, "Twin state changed: #{rerendered}")

  toggle = '[data-panel="hidden"] > .toggle'
  2.times do
    driver.click(driver.elements(toggle).fetch(0))
    shown = wait_for_snapshot(driver, 'hidden twin mount', read: read) { |s| s.dig('revealed', 'ready') }
    assert(shown.dig('revealed', 'text') == caption && shown.dig('revealed', 'count') == 0, "Unexpected revealed twin: #{shown}")
    driver.click(driver.elements('[data-panel="hidden"] > .content .rerender').fetch(0))
    wait_for_snapshot(driver, 'revealed twin increment', read: read) { |s| s.dig('revealed', 'count') == 1 }
    driver.click(driver.elements(toggle).fetch(0))
    wait_for_snapshot(driver, 'revealed twin removal', read: read) { |s| s['revealed'].nil? }
  end
  puts 'PASS: nested panels preserve independent state and hidden panels mount again with their original content'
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

    verify_nested(driver, origin)
  ensure
    driver.close
  end
end
