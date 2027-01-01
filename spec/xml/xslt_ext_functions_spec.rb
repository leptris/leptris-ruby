# frozen_string_literal: true

require "spec_helper"

# Transform-scoped XSLT extension functions (libleptris 1.10.37,
# leptris#2686): Ruby callables registered on a compiled stylesheet
# handle, callable from select/match expressions, predicates, AVTs and
# params expressions, with typed argument conversion and node-set
# return values.
RSpec.describe "XSLT transform-scoped extension functions" do
  let(:doc) do
    Leptris::XML.parse(<<~XML)
      <catalog>
        <item price="30">alpha</item>
        <item price="50">beta</item>
        <item price="10">gamma</item>
      </catalog>
    XML
  end

  def sheet(body, ns: %(xmlns:my="urn:test:ext"))
    Leptris::XML::XSLT.parse(<<~XSL)
      <xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform"
                      #{ns}
                      exclude-result-prefixes="my" version="1.0">
        #{body}
      </xsl:stylesheet>
    XSL
  end

  it "calls a registered function from xsl:value-of select" do
    style = sheet(<<~XSL)
      <xsl:template match="/"><out><xsl:value-of select="my:double-it(21)"/></out></xsl:template>
    XSL
    style.register_function("urn:test:ext", "double-it", 1, 1) { |n| n * 2 }
    expect(style.apply_to(doc).root.content).to eq("42")
    expect(style.serialize(doc)).to include("<out>42</out>")
  end

  it "resolves the namespace URI through any stylesheet prefix" do
    style = sheet(<<~XSL, ns: %(xmlns:zz="urn:test:ext"))
      <xsl:template match="/"><out><xsl:value-of select="zz:double-it(5)"/></out></xsl:template>
    XSL
    style.register_function("urn:test:ext", "double-it", 1, 1) { |n| n * 10 }
    expect(style.apply_to(doc).root.content).to eq("50")
  end

  it "is callable from a predicate with the context node-set argument" do
    style = sheet(<<~XSL)
      <xsl:template match="/"><out><xsl:value-of select="count(//item[my:keep(.)])"/></out></xsl:template>
    XSL
    seen = []
    style.register_function("urn:test:ext", "keep", 1, 1) do |nodes|
      seen << nodes
      nodes.any? { |n| n.content == "beta" }
    end
    expect(style.apply_to(doc).root.content).to eq("1")
    arg = seen.first
    expect(arg).to be_a(Leptris::XML::NodeSet)
    expect(arg.map(&:name)).to all(eq("item"))
    expect(arg.first).to be_a(Leptris::XML::Element)
    expect(arg.first["price"]).to eq("30")
  end

  it "is callable from an attribute value template" do
    style = sheet(<<~XSL)
      <xsl:template match="/"><out tag="{my:upper('abc')}"/></xsl:template>
    XSL
    style.register_function("urn:test:ext", "upper", 1, 1, ->(s) { s.upcase })
    expect(style.apply_to(doc).root["tag"]).to eq("ABC")
  end

  it "converts string, number, boolean and node-set arguments" do
    style = sheet(<<~XSL)
      <xsl:template match="/"><out><xsl:value-of select="my:summary(1.5, true(), 'hi', //item)"/></out></xsl:template>
    XSL
    got = nil
    style.register_function("urn:test:ext", "summary", 4, 4) do |n, b, s, nodes|
      got = [n, b, s, nodes]
      "#{n.class}|#{b.class}|#{s.class}|#{nodes.class}|#{nodes.size}"
    end
    expect(style.apply_to(doc).root.content)
      .to eq("Float|TrueClass|String|Leptris::XML::NodeSet|3")
    n, b, s, nodes = got
    expect(n).to be_a(Float).and eq(1.5)
    expect(b).to be(true)
    expect(s).to eq("hi")
    expect(nodes.map(&:content)).to eq(%w[alpha beta gamma])
  end

  it "converts boolean, number, integer and nil return values" do
    style = sheet(<<~XSL)
      <xsl:template match="/">
        <out half="{my:half(9)}" inc="{my:inc(4)}" empty="{my:none()}">
          <xsl:if test="my:is-yes('yes')">Y</xsl:if>
          <xsl:value-of select="my:none()"/>
        </out>
      </xsl:template>
    XSL
    style.register_function("urn:test:ext", "half", 1, 1) { |n| n / 2.0 }
    style.register_function("urn:test:ext", "inc", 1, 1) { |n| n + 1 }
    style.register_function("urn:test:ext", "none", 0, 0) { nil }
    style.register_function("urn:test:ext", "is-yes", 1, 1) { |s| s == "yes" }
    root = style.apply_to(doc).root
    expect(root["half"]).to eq("4.5")
    expect(root["inc"]).to eq("5")
    expect(root["empty"]).to eq("")
    expect(root.content).to eq("Y")
  end

  it "returns node-sets from callbacks" do
    style = sheet(<<~XSL)
      <xsl:template match="/"><out>
        <copy><xsl:copy-of select="my:identity(//item)"/></copy>
        <first><xsl:copy-of select="my:first(//item)"/></first>
        <arr><xsl:copy-of select="my:reversed(//item)"/></arr>
        <none><xsl:value-of select="count(my:none(//item))"/></none>
      </out></xsl:template>
    XSL
    style.register_function("urn:test:ext", "identity", 1, 1) { |nodes| nodes }
    style.register_function("urn:test:ext", "first", 1, 1) { |nodes| nodes.first }
    style.register_function("urn:test:ext", "reversed", 1, 1) do |nodes|
      nodes.to_a.reverse
    end
    style.register_function("urn:test:ext", "none", 1, 1) { |_nodes| [] }
    root = style.apply_to(doc).root
    expect(root.xpath("copy/item").map(&:content)).to eq(%w[alpha beta gamma])
    expect(root.xpath("first/item").map(&:content)).to eq(%w[alpha])
    expect(root.xpath("arr/item").map(&:content)).to eq(%w[gamma beta alpha])
    expect(root.xpath("none").first.content).to eq("0")
  end

  it "passes node-set attribute arguments from predicates" do
    style = sheet(<<~XSL)
      <xsl:template match="/"><out><xsl:value-of select="count(//item[my:over(@price)])"/></out></xsl:template>
    XSL
    seen = []
    style.register_function("urn:test:ext", "over", 1, 1) do |nodes|
      seen << nodes.first
      nodes.first.value.to_f > 20
    end
    expect(style.apply_to(doc).root.content).to eq("2")
    expect(seen.size).to eq(3)
    expect(seen).to all(be_a(Leptris::XML::ResultAttr))
    expect(seen.map(&:attribute?)).to all(be(true))
    expect(seen.map(&:value)).to eq(%w[30 50 10])
  end

  it "rejects out-of-range calls and bad registrations" do
    style = sheet(<<~XSL)
      <xsl:template match="/"><out><xsl:value-of select="my:double-it(1, 2)"/></out></xsl:template>
    XSL
    style.register_function("urn:test:ext", "double-it", 1, 1) { |n| n * 2 }
    expect { style.apply_to(doc) }
      .to raise_error(Leptris::XML::XPathError)
    expect { style.serialize(doc) }
      .to raise_error(Leptris::XML::XPathError)

    fresh = sheet("<xsl:template match='/'/>")
    expect { fresh.register_function("urn:test:ext", "f", 2, 1) { |a| a } }
      .to raise_error(ArgumentError)
    expect { fresh.register_function("urn:test:ext", "f", -1, 1) { |a| a } }
      .to raise_error(ArgumentError)
    expect { fresh.register_function("urn:test:ext", "f", 0, -2) { |a| a } }
      .to raise_error(ArgumentError)
    expect { fresh.register_function("urn:test:ext", "", 0, 0) { |a| a } }
      .to raise_error(ArgumentError)
    expect { fresh.register_function("urn:test:ext", "f", 0, 0) }
      .to raise_error(ArgumentError)
    expect {
      fresh.register_function("urn:test:ext", "f", 0, 0, proc {}) { |a| a }
    }.to raise_error(ArgumentError)
  end

  it "unregisters functions" do
    style = sheet(<<~XSL)
      <xsl:template match="/"><out><xsl:value-of select="my:double-it(4)"/></out></xsl:template>
    XSL
    style.register_function("urn:test:ext", "double-it", 1, 1) { |n| n * 2 }
    expect(style.apply_to(doc).root.content).to eq("8")
    expect(style.unregister_function("urn:test:ext", "double-it")).to be(true)
    expect { style.apply_to(doc) }
      .to raise_error(Leptris::XML::XPathError)
    expect { style.unregister_function("urn:test:ext", "double-it") }
      .to raise_error(Leptris::XML::Error, /no extension function registered/)
    expect { style.unregister_function("urn:test:ext", "other") }
      .to raise_error(Leptris::XML::Error)
  end

  it "supports multiple registrations, replacement and stylesheet isolation" do
    body = <<~XSL
      <xsl:template match="/"><out a="{my:tag('x')}" b="{my:double-it(3)}"/></xsl:template>
    XSL
    one = sheet(body)
    two = sheet(body)
    one.register_function("urn:test:ext", "tag", 1, 1) { |s| "one:#{s}" }
    one.register_function("urn:test:ext", "double-it", 1, 1) { |n| n * 2 }
    two.register_function("urn:test:ext", "tag", 1, 1) { |s| "two:#{s}" }
    two.register_function("urn:test:ext", "double-it", 1, 1) { |n| n * 3 }
    r1 = one.apply_to(doc).root
    r2 = two.apply_to(doc).root
    expect([r1["a"], r1["b"]]).to eq(["one:x", "6"])
    expect([r2["a"], r2["b"]]).to eq(["two:x", "9"])

    # Re-registration replaces the handler for the same (uri, local).
    one.register_function("urn:test:ext", "tag", 1, 1) { |s| "re:#{s}" }
    expect(one.apply_to(doc).root["a"]).to eq("re:x")
  end

  it "registers unprefixed functions and calls them from params" do
    style = Leptris::XML::XSLT.parse(<<~XSL)
      <xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform" version="1.0">
        <xsl:param name="n" select="hostinc(20)"/>
        <xsl:template match="/"><out><xsl:value-of select="hostinc($n)"/></out></xsl:template>
      </xsl:stylesheet>
    XSL
    style.register_function(nil, "hostinc", 1, 1) { |n| n + 1 }
    expect(style.apply_to(doc).root.content).to eq("22")
    expect(style.serialize(doc, params: { "n" => "hostinc(30)" }))
      .to include("<out>32</out>")
  end

  it "surfaces callback exceptions as transform errors" do
    style = sheet(<<~XSL)
      <xsl:template match="/"><out><xsl:value-of select="my:boom()"/></out></xsl:template>
    XSL
    style.register_function("urn:test:ext", "boom", 0, 0) do
      raise ArgumentError, "kaboom 42"
    end
    expect { style.apply_to(doc) }
      .to raise_error(Leptris::XML::XPathError, /ArgumentError: kaboom 42/)
    expect { style.serialize(doc) }
      .to raise_error(Leptris::XML::XPathError, /ArgumentError: kaboom 42/)

    bad = sheet(<<~XSL)
      <xsl:template match="/"><out><xsl:value-of select="my:bad()"/></out></xsl:template>
    XSL
    bad.register_function("urn:test:ext", "bad", 0, 0) { { not: "a node" } }
    expect { bad.apply_to(doc) }
      .to raise_error(Leptris::XML::XPathError, /unsupported type Hash/)
  end

  it "keeps registered callbacks alive across GC" do
    style = sheet(<<~XSL)
      <xsl:template match="/"><out><xsl:value-of select="my:double-it(5)"/></out></xsl:template>
    XSL
    style.register_function("urn:test:ext", "double-it", 1, 1) { |n| n * 2 }
    GC.start
    GC.start
    expect(style.apply_to(doc).root.content).to eq("10")
  end
end
