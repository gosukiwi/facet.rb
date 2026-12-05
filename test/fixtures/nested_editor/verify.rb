require "tmpdir"
require_relative "../../../framework/test_web_driver"

class FixtureDriver < Facet::TestWebDriver
  def click(element)
    command("element/#{element}/click", {})
  end
end

origin = ARGV.fetch(0, "http://127.0.0.1:3000")

def wait_for(label, timeout: 15)
  deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
  loop do
    value = yield
    return value if value
    raise "Timed out waiting for #{label}" if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
    sleep 0.05
  end
end

def snapshot(driver)
  driver.evaluate(<<~JS)
    const input = document.querySelector('#editor');
    if (!input) return null;
    return {value: input.value, focused: document.activeElement === input,
      start: input.selectionStart, end: input.selectionEnd,
      text: document.querySelector('#text').textContent,
      ready: document.querySelector('#ready').textContent === 'true',
      mount: Number(document.querySelector('#mount').textContent),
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
    initial = wait_for("child mount") { s = snapshot(driver); s if s && s.fetch("mount") > 0 && s.fetch("ready") }
    assert(initial.fetch("value") == "Initial text", "Unexpected initial state: #{initial}")
    driver.fill_in(driver.elements("#editor").fetch(0), "Edited text")
    wait_for("edited value") { s = snapshot(driver); s if s.fetch("value") == "Edited text" && s.fetch("text") == "Edited text" && s.fetch("focused") }
    driver.evaluate("document.querySelector('#editor').setSelectionRange(3, 3)")
    before = snapshot(driver)
    assert(before.fetch("focused") && before.fetch("start") == 3 && before.fetch("end") == 3, "Caret precondition failed: #{before}")
    driver.click(driver.elements("#rerender").fetch(0))
    after = wait_for("parent re-render") { s = snapshot(driver); s if s.fetch("renders") > before.fetch("renders") }
    %w[value focused start end mount].each do |key|
      assert(after.fetch(key) == before.fetch(key), "#{key} changed after parent re-render: #{before} -> #{after}")
    end
    driver.click(driver.elements("#advance").fetch(0))
    replacement = wait_for("child replacement") { s = snapshot(driver); s if s.fetch("mount") > before.fetch("mount") }
    assert(replacement.fetch("value") == "Next text", "Unexpected replacement state: #{replacement}")
    puts "PASS: edited state, focus, caret and mount survive matching props; changed props replace child"
  ensure
    driver.close
  end
end
