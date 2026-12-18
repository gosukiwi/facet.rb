# frozen_string_literal: true

# Captures portal content under its own render scope and serializes an inert placeholder.
module HTML
  # Builds the inert template carrying a portal's scope path, authoring owner, target, and escaped content markup.
  PortalTemplate = Data.define(:key, :kind, :target, :content, :development, :owner) do
    def markup
      "<template#{attributes}></template>"
    end

    private

    def attributes
      [
        HTML.attribute('data-ruby-portal', key),
        HTML.attribute('data-ruby-portal-kind', kind),
        target_attribute,
        owner_attribute,
        HTML.attribute('data-ruby-portal-content', content),
        development_attribute
      ].join
    end

    def target_attribute
      HTML.attribute('data-ruby-portal-target', target) unless kind == 'body'
    end

    def owner_attribute
      HTML.attribute('data-ruby-portal-owner', owner) unless owner.nil?
    end

    def development_attribute
      HTML.attribute('data-ruby-portal-development', 'true') if development
    end
  end
  private_constant :PortalTemplate

  def self.portal(call_site, to, development: false, &block)
    raise ArgumentError, 'portal requires a block' unless block

    kind, target = portal_target(to)
    owner = Scope.component_root_path || Scope.current_path
    key, content = portal_content(call_site, &block)
    placeholder = PortalTemplate.new(key, kind, target, content, development ? true : false, owner)
    Fragment.new([placeholder.markup])
  end

  def self.portal_content(call_site)
    Scope.with_invocation(call_site, nil) do
      key = Scope.current_path
      value = yield
      [key, value.is_a?(Fragment) ? value.markup : child(value)]
    end
  end

  def self.portal_target(to)
    case to
    when nil then ['body', nil]
    when Symbol then ['id', uid(to)]
    when String then ['selector', portal_selector(to)]
    else portal_target_error(to)
    end
  end

  def self.portal_selector(to)
    portal_target_error(to, 'non-empty ') if to.empty?
    to
  end

  def self.portal_target_error(to, qualifier = '')
    message = "Portal to must be a #{qualifier}CSS selector String, Symbol, or nil, " \
              "got #{to.inspect} (#{to.class})"
    raise ArgumentError, message
  end
  private_class_method :portal_content, :portal_target, :portal_selector, :portal_target_error
end
