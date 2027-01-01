# frozen_string_literal: true

# Attribute-kind item from an XPath result set (ruby#153): the
# engine exposes synthetic attribute nodes whose name and value are
# readable only through the live result handle — the NodeSet
# captures both at materialization time and hands them to this
# wrapper, so the faces stay usable after the result is freed.
#
#     doc.xpath("//item/@id").first.name  # => "id"
#     doc.xpath("//item/@id").first.value # => "1"
#
class Leptris::XML::ResultAttr < Leptris::XML::Node
  def initialize(c_ptr, document, name, value, parent: nil, node_type: nil)
    super(c_ptr, document, parent: parent, node_type: node_type)
    @attr_name = name
    @attr_value = value
  end

  def name
    @attr_name
  end

  # Nokogiri's Attr#value is the attribute's string value.
  def value
    @attr_value
  end

  def content
    @attr_value
  end

  def to_s
    @attr_value
  end

  def attribute?
    true
  end

  # The owning element (moxml#679): the wrapper is anchored on the
  # owner at materialization (engine 1.9.470's
  # leptris_xpath_result_node_owner), so prefix resolution and
  # rebinding have an anchor the freed result handle cannot serve.
  # Synthetic nodes carry no tree edges — Node#parent's engine walk
  # can never answer for them, so the captured owner IS the parent.
  def parent
    @parent
  end

  def element
    parent
  end

  # The prefix as written in the qualified name (bytes before the
  # colon), nil for a no-namespace attribute — the same name-derived
  # semantics as Leptris::XML::Attr#prefix.
  def prefix
    return nil unless @attr_name

    i = @attr_name.index(":")
    i ? @attr_name[0, i] : nil
  end

  # The attribute's namespace URI, resolved through the owner
  # element's in-scope declarations at read time. nil for a
  # no-namespace attribute or an undeclared prefix; xml is prebound
  # to http://www.w3.org/XML/1998/namespace.
  def namespace
    return nil unless prefix && element
    scope = element
    while scope
      hit = scope.namespace_definitions.find { |d| d.prefix == prefix }
      return hit.href if hit
      scope = scope.parent
    end
    return "http://www.w3.org/XML/1998/namespace" if prefix == "xml"
    nil
  end
  alias namespace_uri namespace
end
