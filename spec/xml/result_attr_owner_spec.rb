# frozen_string_literal: true

require "leptris/xml"

RSpec.describe "ResultAttr owner faces (moxml#679)" do
  let(:doc) do
    Leptris::XML::Document.parse(<<~XML)
      <root xmlns:p="urn:p" xmlns:q="urn:q">
        <child p:k="pv" plain="v">t</child>
      </root>
    XML
  end
  let(:child) { doc.root.at_xpath("child") }

  it "anchors a prefixed @* result on its owner element (at_xpath seam)" do
    attr = child.at_xpath("@p:k")
    expect(attr.name).to eq("p:k")
    expect(attr.value).to eq("pv")
    expect(attr.parent).to be_a(Leptris::XML::Element)
    expect(attr.parent.name).to eq("child")
    expect(attr.prefix).to eq("p")
    expect(attr.namespace).to eq("urn:p")
  end

  it "the owner is the same wrapper as the tree's child element" do
    attr = child.at_xpath("@p:k")
    expect(attr.element).to equal(child)
  end

  it "anchors through the nodeset path too" do
    attr = doc.xpath("//child/@p:k").first
    expect(attr.parent.name).to eq("child")
    expect(attr.namespace).to eq("urn:p")
  end

  it "an unprefixed attribute has no prefix and no namespace" do
    attr = child.at_xpath("@plain")
    expect(attr.prefix).to be_nil
    expect(attr.namespace).to be_nil
  end

  it "an undeclared prefix resolves to nil, not a string fallback" do
    doc2 = Leptris::XML::Document.parse("<r><a u:k='v'/></r>")
    attr = doc2.root.at_xpath("a/@u:k")
    expect(attr.prefix).to eq("u")
    expect(attr.namespace).to be_nil
  end

  it "the xml prefix is prebound" do
    doc2 = Leptris::XML::Document.parse(
      "<r><a xml:lang='en'/></r>"
    )
    attr = doc2.root.at_xpath("a/@xml:lang")
    expect(attr.namespace).to eq("http://www.w3.org/XML/1998/namespace")
  end

  it "namespace reads work after the owner scope gains a nearer declaration" do
    doc2 = Leptris::XML::Document.parse(<<~XML)
      <root xmlns:p="urn:outer">
        <inner xmlns:p="urn:inner"><a p:k="v"/></inner>
      </root>
    XML
    attr = doc2.root.at_xpath("inner/a/@p:k")
    expect(attr.namespace).to eq("urn:inner")
  end
end
