# frozen_string_literal: true

require "leptris/xml"

RSpec.describe "strict XML/Namespaces validation (leptris#2607)" do
  it "exposes the STRICT_WF parse flag and option" do
    expect(Leptris::XML::ParseOptions::STRICT_WF).to eq(512)
    expect(Leptris::XML::ParseOptions.strict_wf).to be_strict_wf
    expect(Leptris::XML::ParseOptions.new).not_to be_strict_wf
    expect(Leptris::XML::ParseOptions.strict_wf.flags).to eq(512)
  end

  it "parses a well-formed namespaced document with strict_wf" do
    xml = '<r xmlns="urn:x" xmlns:p="urn:y"><p:a p:k="1">t</p:a></r>'
    doc = Leptris::XML::Document.parse(xml, strict_wf: true)
    expect(doc.root.name).to eq("r")
    expect(doc.root.first_element_child.prefix).to eq("p")
  end

  it "accepts the STRICT_WF flag via ParseOptions" do
    doc = Leptris::XML::Document.parse(
      '<r xmlns:p="urn:y"><p:a/></r>',
      options: Leptris::XML::ParseOptions.strict_wf
    )
    expect(doc.root.first_element_child.prefix).to eq("p")
  end

  it "raises ParseError on an unbound element prefix" do
    expect do
      Leptris::XML::Document.parse("<r><p:a/></r>", strict_wf: true)
    end.to raise_error(Leptris::XML::ParseError,
                       /unbound namespace prefix 'p'/)
  end

  it "raises ParseError on an unbound attribute prefix" do
    expect do
      Leptris::XML::Document.parse('<r p:a="1"/>', strict_wf: true)
    end.to raise_error(Leptris::XML::ParseError,
                       /unbound namespace prefix 'p' on attribute/)
  end

  it "raises ParseError on duplicate expanded-name attributes" do
    xml = '<r xmlns:p="urn:x" xmlns:q="urn:x" p:a="1" q:a="2"/>'
    expect do
      Leptris::XML::Document.parse(xml, strict_wf: true)
    end.to raise_error(Leptris::XML::ParseError, /duplicate attribute/)
  end

  it "raises even when recover: true is in effect" do
    expect do
      Leptris::XML::Document.parse("<r><p:a/></r>", strict_wf: true,
                                                   recover: true)
    end.to raise_error(Leptris::XML::ParseError)
  end

  it "raises ParseError on a forbidden XML character" do
    expect do
      Leptris::XML::Document.parse("<r>\x01</r>", strict_wf: true)
    end.to raise_error(Leptris::XML::ParseError,
                       /invalid XML character U\+0001/)
  end

  it "keeps the default lane lenient without strict_wf" do
    doc = Leptris::XML::Document.parse("<r><p:a/></r>", strict: true)
    expect(doc.root.first_element_child.name).to eq("p:a")
  end
end
