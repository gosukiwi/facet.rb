require_relative "../support/route_fixture"

class ViewValidationTest < Minitest::Test
  include RouteFixture

  def test_build_rejects_a_tampered_import_map_url
    write("config/javascript.json", JSON.generate("pins" => {"sample" => {
      "requested" => "1.2.3", "path" => "main.mjs", "version" => "1.2.3",
      "url" => "</script><script>unexpected</script>", "integrity" => "sha384-" + "A" * 64
    }}))

    output, status = build
    refute status.success?
    assert_includes output, 'config/javascript.json: Invalid URL or integrity for "sample"'
  end

  def test_facet_runtime_rejects_props_paired_tags_and_client_and_mail_views
    ['<FacetRuntime value="x" />', '<FacetRuntime></FacetRuntime>'].each do |tag|
      page("app/page.rbx", "HomePage", tag)
      output, status = build
      refute status.success?, tag
      assert_includes output, "FacetRuntime must be self-closing with no props"
    end
    File.unlink(File.join(@root, "app/page.rbx"))
    write("mailers/welcome.rbx", "module WelcomeMail\n  def self.render\n    <FacetRuntime />\n  end\nend\n")
    output, status = build
    refute status.success?
    assert_includes output, "FacetRuntime is not allowed in mail views"
    File.unlink(File.join(@root, "mailers/welcome.rbx"))
    write("app/widget.client.rbx", "class Widget\n  def render\n    <FacetRuntime />\n  end\nend\n")
    write("app/page.rbx", "require_relative './widget.client.rbx'\nmodule HomePage\n  def self.render(_request)\n    <Widget />\n  end\nend\n")
    output, status = build
    refute status.success?
    assert_includes output, "FacetRuntime requires a server view"
  end

  def test_mail_style_url_requires_an_unescaped_closing_parenthesis
    write("mailers/card.mail.css", '.button { background: url(a\); color: red; }')
    write("mailers/welcome.rbx", "import_css \"./card.mail.css\", as: CardStyles\nmodule WelcomeMail; end\n")
    output, status = build
    refute status.success?
    assert_includes output, "card.mail.css:1: expected the end of the declaration block"
  end

  def test_mail_styles_reject_unsupported_rules_and_duplicate_exports
    { ".a, .b { color: red }" => 1, ".a:hover { color: red }" => 1,
      "@media screen { .a { color: red } }" => 1, ".a { .b { color: red } }" => 1,
      ".a { color:red }\n.a { color:blue }" => 2 }.each do |css, line|
      write("mailers/card.mail.css", css)
      write("mailers/welcome.rbx", "import_css \"./card.mail.css\", as: CardStyles\nmodule WelcomeMail; end\n")
      output, status = build
      refute status.success?, css
      assert_match(/card\.mail\.css:#{line}:/, output, css)
    end
  end

  def test_mail_template_rejects_literal_script
    ["script", "sCrIpT"].each do |tag|
      write("mailers/welcome.rbx", "module WelcomeMail\n  def self.render\n    <#{tag}>alert(1)</#{tag}>\n  end\nend\n")
      output, status = build
      refute status.success?
      assert_match(/welcome\.rbx:3:.*script.*not allowed/i, output)
    end
  end

  def test_css_import_reports_a_missing_source_at_the_declaration
    write("app/page.rbx", <<~RBX)
      # source view
      import_css "./missing.module.css", as: Sheet
      module HomePage
      end
    RBX

    output, status = build

    refute status.success?
    assert_includes output, 'app/page.rbx:2: cannot find CSS module "./missing.module.css"'
  end

  def test_css_import_reports_an_unknown_export_at_the_use
    write("app/present.module.css", ".present { color: red }")
    write("app/page.rbx", <<~RBX)
      import_css "./present.module.css", as: Sheet
      module HomePage
        def self.render(_request)
          <p
            title="Example"
            class={Sheet.missing}
          >Example</p>
        end
      end
    RBX

    output, status = build

    refute status.success?
    assert_match(/app\/page\.rbx:6: CSS module .*present\.module\.css.*has no export "missing"/, output)
  end

  def test_css_module_reports_a_top_level_import
    write("app/styles.module.css", <<~'CSS')
      @layer layer\";
      @IMPORT url("./elsewhere.css");
      .field { color: red }
    CSS
    write("app/page.rbx", <<~RBX)
      import_css "./styles.module.css", as: Styles
      module HomePage
      end
    RBX

    output, status = build

    refute status.success?
    assert_includes output, 'app/page.rbx:1: CSS module "app/styles.module.css" cannot use @import'
  end

  def test_css_module_reports_a_top_level_namespace
    write("app/styles.module.css", <<~'CSS')
      @layer layer\";
      @namespace svg url(http://www.w3.org/2000/svg);
      svg|a.field { color: red }
    CSS
    write("app/page.rbx", <<~RBX)
      import_css "./styles.module.css", as: Styles
      module HomePage
      end
    RBX

    output, status = build

    refute status.success?
    assert_includes output, 'app/page.rbx:1: CSS module "app/styles.module.css" cannot use @namespace'
  end

  def test_css_module_reports_composing_an_unknown_local_export
    write("app/styles.module.css", ".field { composes: missing; color: red }")
    write("app/page.rbx", <<~RBX)
      import_css "./styles.module.css", as: Styles
      module HomePage
        def self.render(_request)
          <p class={Styles.field}>Example</p>
        end
      end
    RBX

    output, status = build

    refute status.success?
    assert_includes output, 'app/page.rbx:1: CSS module "app/styles.module.css" export "field" composes unknown local export "missing"'
  end

  def test_css_import_requires_a_literal_top_level_declaration
    write("app/page.rbx", <<~RBX)
      module HomePage
        import_css "./present.module.css", as: Styles
      end
    RBX

    output, status = build

    refute status.success?
    assert_includes output, 'app/page.rbx:2: import_css must be a top-level declaration'
  end

  def test_reports_missing_rbx_imports_at_the_source_line
    write("app/page.rbx", <<~RUBY)
      # source view
      require_relative "../components/missing.rbx"
      module HomePage
      end
    RUBY

    output, status = build

    refute status.success?
    assert_includes output, 'app/page.rbx:2: cannot find require_relative "../components/missing.rbx"'
  end
end
