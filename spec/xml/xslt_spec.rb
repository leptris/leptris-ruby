# frozen_string_literal: true

require "tmpdir"

require "spec_helper"

RSpec.describe Leptris::XML::XSLT do
  let(:doc) do
    Leptris::XML.parse(<<~XML)
      <catalog>
        <item id="1" price="30">alpha</item>
        <item id="2" price="50">beta</item>
        <item id="3" price="10">gamma</item>
      </catalog>
    XML
  end

  let(:style) do
    described_class.parse(<<~XSL)
      <xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform" version="1.0">
        <xsl:template match="/">
          <summary total="{sum(//item/@price)}" count="{count(//item)}">
            <xsl:for-each select="//item">
              <line id="{@id}"><xsl:value-of select="."/></line>
            </xsl:for-each>
          </summary>
        </xsl:template>
      </xsl:stylesheet>
    XSL
  end

  it "compiles once and applies to documents" do
    result = style.apply_to(doc)
    expect(result).to be_a(Leptris::XML::Document)
    expect(result.root.name).to eq("summary")
    expect(result.root["total"]).to eq("90")
    expect(result.root["count"]).to eq("3")
    expect(result.root.xpath("//line").map(&:content)).to eq(%w[alpha beta gamma])
    expect(result.root.xpath("//line").map { |l| l["id"] }).to eq(%w[1 2 3])
  end

  it "applies the same compiled stylesheet to many documents" do
    other = Leptris::XML.parse("<catalog><item price=\"7\">x</item></catalog>")
    expect(style.apply_to(other).root["total"]).to eq("7")
    expect(style.apply_to(doc).root["total"]).to eq("90") # source unchanged
  end

  it "serializes fragments through apply_string" do
    fragment_style = described_class.parse(<<~XSL)
      <xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform" version="1.0">
        <xsl:template match="//item"><xsl:value-of select="@id"/> </xsl:template>
        <xsl:template match="text()"/>
      </xsl:stylesheet>
    XSL
    out = fragment_style.serialize(doc)
    # Binding contract: the engine's serialized result as a UTF-8
    # String. (Whitespace around the emitted values follows the
    # engine's built-in template rules — not pinned here.)
    body = out.sub(/\A<\?xml[^>]*\?>/, "")
    expect(out.encoding).to eq(Encoding::UTF_8)
    expect(body.scan(/\d/)).to eq(%w[1 2 3])
  end

  it "raises on stylesheet syntax errors" do
    expect { described_class.parse("<xsl:stylesheet") }
      .to raise_error(Leptris::XML::XPathError, /parse failed/)
  end

  it "rejects bad select expressions at COMPILE time" do
    # The engine compiles select/test expressions when the stylesheet
    # parses — a bad XPath never reaches apply.
    expect {
      described_class.parse(<<~XSL)
        <xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform" version="1.0">
          <xsl:template match="/"><xsl:value-of select="cause[('/'/0]"/></xsl:template>
        </xsl:stylesheet>
      XSL
    }.to raise_error(Leptris::XML::XPathError, /parse failed/)
  end

  it "loads stylesheets from a file" do
    path = File.join(Dir.mktmpdir, "style.xsl")
    File.write(path, <<~XSL)
      <xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform" version="1.0">
        <xsl:template match="/"><done/></xsl:template>
      </xsl:stylesheet>
    XSL
    expect(described_class.parse_file(path).apply_to(doc).root.name).to eq("done")
  end

  it "leaves the source document untouched" do
    before = doc.to_xml(no_decl: true)
    style.apply_to(doc)
    expect(doc.to_xml(no_decl: true)).to eq(before)
  end

  # leptris/leptris#2450 (engine 1.10.16): the document face carries
  # the transform's top-level nodes. A value-of-only sheet used to
  # answer an EMPTY document — apply_to(doc).to_xml was "" where
  # serialize(doc) answered the text.
  it "carries a value-of-only result as top-level text (leptris#2450)" do
    xsl = described_class.parse(<<~XSL)
      <xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform" version="1.0">
        <xsl:template match="/"><xsl:value-of select="count(//item)"/></xsl:template>
      </xsl:stylesheet>
    XSL
    result = xsl.apply_to(doc)
    expect(result.root).to be_nil
    expect(result.to_xml).to eq("3")
    expect(xsl.serialize(doc)).to eq("<?xml version=\"1.0\"?>\n3")
  end

  it "escapes top-level result text like element content (leptris#2450)" do
    xsl = described_class.parse(<<~XSL)
      <xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform" version="1.0">
        <xsl:template match="/"><xsl:value-of select="//item[1]"/></xsl:template>
      </xsl:stylesheet>
    XSL
    source = Leptris::XML.parse("<catalog><item>a&lt;b &amp; c</item></catalog>")
    expect(xsl.apply_to(source).to_xml).to eq("a&lt;b &amp; c")
  end
end

RSpec.describe "libleptris 1.9.3 surface" do
  it "reads document-level comments (prolog and epilog, #578)" do
    doc = Leptris::XML.parse(
      %(<?pi data?><!-- prolog c --><r/><!-- epilog c -->))
    expect(doc.comments).to eq([" prolog c ", " epilog c "])
    expect(doc.comments.first.encoding).to eq(Encoding::UTF_8)
    expect(doc.processing_instructions).to eq([["pi", "data"]])
  end

  it "accepts dataless PIs (#577)" do
    doc = Leptris::XML.parse(%(<?standalone?><r/><?tail?>))
    expect(doc.processing_instructions)
      .to eq([["standalone", ""], ["tail", ""]])
  end

  it "normalizes attribute values per XML 1.0 §3.3.3 (#576)" do
    # CDATA rule: literal whitespace is REPLACED with a space
    # (tab -> space), not collapsed — runs stay; character
    # REFERENCES to whitespace append verbatim.
    doc = Leptris::XML.parse(%(<r a=" x	y  z " b="x&#9;y" c="&lt;&gt;&amp;"/>))
    expect(doc.root["a"]).to eq(" x y  z ")
    expect(doc.root["b"]).to eq("x\ty")
    expect(doc.root["c"]).to eq("<>&")
  end
end
