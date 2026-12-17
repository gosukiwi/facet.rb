require "tmpdir"
require "uri"
require_relative "../../../framework/test_web_driver"

class FixtureDriver < Facet::TestWebDriver
  def click(element)
    command("element/#{element}/click", {})
  end
end

origin = ARGV.fetch(0, "http://127.0.0.1:3000")
mode = ARGV.fetch(1, "prod")
raise "Usage: ruby verify.rb ORIGIN [dev|prod]" unless %w[dev prod].include?(mode)

def assert(condition, message)
  raise message unless condition
end

def wait_for_snapshot(driver, label, timeout: 15, read: method(:snapshot))
  deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
  loop do
    value = read.call(driver)
    return value if value && yield(value)
    raise "Timed out waiting for #{label}; last snapshot: #{value.inspect}" if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
    sleep 0.05
  end
end

def snapshot(driver)
  driver.evaluate(<<~JS)
    const counters = [...document.querySelectorAll('#counters .counter')];
    const multi = [...document.querySelectorAll('#multi-list .multi')];
    const text = selector => document.querySelector(selector)?.textContent ?? null;
    const number = selector => Number(document.querySelector(selector)?.textContent ?? -1);
    return {
      ready: document.querySelector('#sibling-keys')?.dataset.ready === 'true',
      htmlOrder: [...document.querySelectorAll('#html-rows > li')].map(element => element.dataset.row),
      htmlInputSame: window.__savedHtmlInput === document.querySelector('#input-alpha'),
      htmlRowSame: window.__savedHtmlRow === document.querySelector('[data-row="alpha"]'),
      htmlInputValue: document.querySelector('#input-alpha')?.value ?? null,
      htmlOutput: text('#output-alpha'),
      focusedId: document.activeElement?.id ?? null,
      counterOrder: counters.map(element => element.dataset.counter),
      counterMounts: counters.map(element => Number(element.dataset.mount)),
      counterCounts: counters.map(element => Number(element.querySelector('.count').textContent)),
      savedFirstCounterSame: window.__savedFirstCounter === document.querySelector('[data-counter="first"]'),
      savedFirstCounterConnected: window.__savedFirstCounter?.isConnected ?? false,
      firstCount: number('[data-counter="first"] .count'),
      firstMount: Number(document.querySelector('[data-counter="first"]')?.dataset.mount ?? -1),
      singleMount: Number(document.querySelector('[data-counter="single"]')?.dataset.mount ?? -1),
      singleCount: number('[data-counter="single"] .count'),
      savedSingleSame: window.__savedSingle === document.querySelector('[data-counter="single"]'),
      multiOrder: multi.map(element => `${element.dataset.group}:${element.dataset.part}`),
      multiA1Same: window.__multiA1 === document.querySelector('.multi[data-group="A"][data-part="1"]'),
      multiA2Same: window.__multiA2 === document.querySelector('.multi[data-group="A"][data-part="2"]'),
      multiB1Same: window.__multiB1 === document.querySelector('.multi[data-group="B"][data-part="1"]'),
      multiB2Same: window.__multiB2 === document.querySelector('.multi[data-group="B"][data-part="2"]'),
      multiA1Connected: window.__multiA1?.isConnected ?? false,
      multiA2Connected: window.__multiA2?.isConnected ?? false,
      duplicateMarkers: [...document.querySelectorAll('#duplicate-keys span')].map(element => element.getAttribute('data-ruby-key')),
      warnings: window.facetWarnings ?? [],
      logs: window.facetLogs ?? [],
      errors: window.facetErrors ?? []
    };
  JS
end

def duplicate_warnings(state)
  state.fetch("warnings").select do |line|
    line.start_with?("Facet warning:") && line.include?("duplicate sibling keys")
  end
end

Dir.mktmpdir("sibling-keys-driver") do |workspace|
  driver = FixtureDriver.new(workspace)
  begin
    driver.start
    driver.navigate(URI.join(origin, "/").to_s)
    initial = wait_for_snapshot(driver, "sibling keys demo mount", read: method(:snapshot)) do |state|
      state["ready"] && state["counterOrder"].length == 3 && state["singleMount"] > 0
    end
    assert(initial["htmlOrder"] == %w[alpha beta gamma], "Unexpected initial HTML order: #{initial}")
    assert(initial["counterOrder"] == %w[first second single], "Unexpected initial counter order: #{initial}")
    assert(initial["multiOrder"] == %w[A:1 A:2 B:1 B:2], "Unexpected initial multi-root order: #{initial}")
    assert(initial["duplicateMarkers"] == [nil, nil], "Duplicate keys should omit markers: #{initial}")

    driver.evaluate(<<~JS)
      window.__savedHtmlInput = document.querySelector('#input-alpha');
      window.__savedHtmlRow = document.querySelector('[data-row="alpha"]');
      window.__savedFirstCounter = document.querySelector('[data-counter="first"]');
      window.__savedSingle = document.querySelector('[data-counter="single"]');
      window.__multiA1 = document.querySelector('.multi[data-group="A"][data-part="1"]');
      window.__multiA2 = document.querySelector('.multi[data-group="A"][data-part="2"]');
      window.__multiB1 = document.querySelector('.multi[data-group="B"][data-part="1"]');
      window.__multiB2 = document.querySelector('.multi[data-group="B"][data-part="2"]');
    JS

    driver.fill_in(driver.elements("#input-alpha").fetch(0), "Typed")
    wait_for_snapshot(driver, "typed keyed HTML input") do |state|
      state["htmlInputValue"] == "Typed" && state["htmlOutput"] == "Typed" && state["focusedId"] == "input-alpha"
    end
    driver.evaluate("document.querySelector('#reorder-html').click()")
    reordered_html = wait_for_snapshot(driver, "keyed HTML reorder") do |state|
      state["htmlOrder"] == %w[gamma beta alpha]
    end
    assert(reordered_html["htmlInputSame"] && reordered_html["htmlRowSame"], "Keyed HTML node was replaced: #{reordered_html}")
    assert(reordered_html["focusedId"] == "input-alpha", "Keyed HTML reorder lost focus: #{reordered_html}")
    assert(reordered_html["htmlInputValue"] == "Typed" && reordered_html["htmlOutput"] == "Typed", "Keyed HTML reorder lost input: #{reordered_html}")
    puts "PASS: keyed HTML reorder moves the node, keeps focus and input value"

    driver.click(driver.elements('[data-counter="first"] .increment').fetch(0))
    counted = wait_for_snapshot(driver, "first counter increment") { |state| state["firstCount"] == 1 }
    first_mount = counted["firstMount"]
    driver.click(driver.elements("#reorder-counters").fetch(0))
    reordered_counters = wait_for_snapshot(driver, "keyed client component reorder") do |state|
      state["counterOrder"] == %w[second first single]
    end
    assert(reordered_counters["savedFirstCounterSame"] && reordered_counters["savedFirstCounterConnected"],
           "Keyed client component node was replaced: #{reordered_counters}")
    assert(reordered_counters["firstCount"] == 1 && reordered_counters["firstMount"] == first_mount,
           "Keyed client component lost instance state: #{reordered_counters}")
    assert(reordered_counters["logs"].none? { |line| line.start_with?("unmounted") },
           "Keyed client component reorder unmounted: #{reordered_counters}")
    puts "PASS: keyed client component reorder preserves the DOM node and instance state"

    old_single_mount = reordered_counters["singleMount"]
    driver.click(driver.elements("#change-key").fetch(0))
    changed = wait_for_snapshot(driver, "keyed client component key change") do |state|
      state["singleMount"] != old_single_mount && state["singleCount"] == 0 && !state["savedSingleSame"]
    end
    new_single_mount = changed["singleMount"]
    waits = wait_for_snapshot(driver, "unmount and mount logs") do |state|
      state["logs"].any? { |line| line == "unmounted single #{old_single_mount}" } &&
        state["logs"].any? { |line| line == "mounted single #{new_single_mount}" }
    end
    assert(changed["singleMount"] > old_single_mount, "Keyed client component did not mount fresh: #{changed}")
    assert(waits["logs"].include?("unmounted single #{old_single_mount}"), "Keyed client component did not unmount: #{waits}")
    puts "PASS: keyed client component key change replaces the node and runs unmount and mount"

    driver.click(driver.elements("#reorder-multi").fetch(0))
    reordered_multi = wait_for_snapshot(driver, "multi-root component reorder") do |state|
      state["multiOrder"] == %w[B:1 B:2 A:1 A:2]
    end
    assert(reordered_multi.values_at("multiA1Same", "multiA2Same", "multiB1Same", "multiB2Same").all?,
           "Multi-root component reorder replaced roots: #{reordered_multi}")
    puts "PASS: keyed multi-root component moves all roots together"

    driver.click(driver.elements("#change-multi-key").fetch(0))
    changed_multi = wait_for_snapshot(driver, "multi-root key change") do |state|
      !state["multiA1Same"] && !state["multiA2Same"] && !state["multiA1Connected"] && !state["multiA2Connected"]
    end
    assert(changed_multi["multiB1Same"] && changed_multi["multiB2Same"],
           "Multi-root key change replaced unrelated roots: #{changed_multi}")
    puts "PASS: keyed multi-root component key change replaces all roots"

    if mode == "dev"
      warned = wait_for_snapshot(driver, "development duplicate key warning") do |state|
        !duplicate_warnings(state).empty?
      end
      assert(!duplicate_warnings(warned).empty?, "Expected duplicate key warning in development: #{warned}")
      puts "PASS: development duplicate-key warning reached console.warn"
    else
      final = wait_for_snapshot(driver, "production render complete") { |state| state["ready"] }
      assert(duplicate_warnings(final).empty?, "Unexpected duplicate key warning in production: #{final}")
      puts "PASS: production build emits no duplicate-key warning"
    end

    final = snapshot(driver)
    assert(final["errors"].empty?, "Browser console errors: #{final['errors']}")
  ensure
    driver.close
  end
end
