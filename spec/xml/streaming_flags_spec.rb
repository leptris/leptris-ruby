# frozen_string_literal: true

require "spec_helper"
require "tempfile"

# Door A parse opt-outs on the streaming path (libleptris 1.9.283,
# #1459): LEPTRIS_PARSE_SKIP_DUP_DETECTION and
# LEPTRIS_PARSE_SKIP_SOURCE_POSITIONS reach iterparse, pull, the
# SAX recorder, and the callback SAX IO path. Duplicate attributes
# are admitted with the first value winning (DOM parity); error
# positions degrade to the last tracked state.
RSpec.describe "streaming Door A opt-outs (1.9.283)" do
  let(:dup_xml) do
    %(<log><entry id="1" id="2"><msg>a</msg></entry></log>)
  end
  let(:skip_dup) { Leptris::XML::ParseOptions.skip_dup_detection }

  it "iterparse admits duplicate attributes, first value wins" do
    flagless = []
    Leptris::XML::Iterparse.parse(dup_xml) { |e| flagless << e["id"] }
    expect(flagless).to eq([]) # parse failure yields nothing

    seen = []
    Leptris::XML::Iterparse.parse(dup_xml, options: skip_dup) do |e|
      seen << e["id"]
    end
    expect(seen).to eq(%w[1])
  end

  it "iterparse.parse_file carries the same opt-out" do
    file = Tempfile.new("dup")
    file.write(dup_xml)
    file.close
    begin
      seen = []
      Leptris::XML::Iterparse.parse_file(file.path, options: skip_dup) do |e|
        seen << e["id"]
      end
      expect(seen).to eq(%w[1])
    ensure
      file.unlink
    end
  end

  it "pull admits duplicate attributes, first value wins" do
    flagless = Leptris::XML::Pull::Parser.parse(dup_xml).each.to_a
    expect(flagless.map { |ev| ev[:type] }).to include(:error) # redefinition reported

    entries = Leptris::XML::Pull::Parser.parse(dup_xml, options: skip_dup).each.to_a
    entry = entries.find do |ev|
      ev[:type] == :start_element && ev[:name] == "entry"
    end
    expect(entry.attrs["id"]).to eq("1") # first value, DOM parity
  end

  it "the SAX recorder accepts the position opt-out" do
    recorder = Leptris::XML::SAX::Recorder.open(
      options: Leptris::XML::ParseOptions.skip_source_positions
    )
    begin
      recorder.feed(dup_xml, final: true)
      seen = []
      recorder.each_event(:start_element) { |kind, name, *| seen << [kind, name] }
      expect(seen).to include([:start_element, "entry"])
    ensure
      recorder.free
    end
  end

  it "default (no options) keeps the flagless C twins" do
    names = []
    Leptris::XML::Iterparse.parse("<root><a/></root>") do |el|
      names << el.name
    end
    expect(names).to eq(%w[a])
  end

  it "rejects non-ParseOptions option objects" do
    expect do
      Leptris::XML::Iterparse.parse("<r/>", options: 0x4) { |_e| }
    end.to raise_error(ArgumentError, /ParseOptions/)
  end
end

# 1.9.291: removed nodes leave clean orphans — re-appending a
# removed node must not splice the stale sibling run into the new
# parent (leptris-ruby#370), and prefixed wildcards are
# namespace-scoped (leptris-ruby#368).
RSpec.describe "1.9.291 engine fixes" do
  it "remove/re-append never cycles the tree (#370)" do
    doc = Leptris::XML::Document.parse(%(<r><a/><b/><c/></r>))
    a, b, = doc.root.element_children.to_a
    doc.root.remove_child(b)
    doc.root.add_child(b)
    expect(doc.root.to_xml).to eq(%(<r><a/><c/><b/></r>))
    doc2 = Leptris::XML::Document.parse(%(<p><x/><y/></p>))
    q = doc2.create_element("q")
    doc2.root.add_child(q)
    x = doc2.root.element_children.first
    doc2.root.remove_child(x)
    q = doc2.root.element_children[1]
    q.add_child(x)
    expect(doc2.to_xml).to include(%(<q><x/></q>))
  end

  it "prefix:* stays namespace-scoped (#368)" do
    doc = Leptris::XML::Document.parse(
      %(<r xmlns:m="urn:m" xmlns:n="urn:n"><m:e1/><n:e2/><plain/></r>))
    expect(doc.xpath("//m:*").map(&:name)).to eq(%w[e1])
    expect(doc.xpath(".//n:*").map(&:name)).to eq(%w[e2])
    expect(doc.xpath("//m:*").size).to eq(1)
  end

  it "descriptor row layouts match the engine (skew gate)" do
    tree = { name: "r", children: [{ name: "c" }] }
    expect { Leptris::XML::Descriptor.build(tree) }.not_to raise_error
  end
end

# 1.9.292: set_root ADOPTS foreign roots (leptris-ruby#371) — the
# subtree is deep-copied into the target pool; the source document
# loses the element; the installed handle is what the binding wraps.
RSpec.describe "Document#root= cross-document adoption (#371)" do
  it "adopts a foreign root by deep copy" do
    doc = Leptris::XML::Document.parse(%(<old><a/></old>))
    newdoc = Leptris::XML::Document.parse(
      %(<new xmlns:x="urn:x"><b x:attr="v">t<c/></b></new>))
    doc.root = newdoc.root
    expect(doc.root.name).to eq("new")
    expect(doc.root.element_children.map(&:name)).to eq(%w[b])
    expect(doc.root.element_children.first["x:attr"]).to eq("v")
    expect(doc.root.element_children.first.content).to eq("t")
    expect(doc.root.element_children.first.element_children.map(&:name))
      .to eq(%w[c])
    expect(newdoc.root).to be_nil  # source lost the element
  end

  it "same-document root= keeps the fast path" do
    doc = Leptris::XML::Document.parse(%(<r><a/></r>))
    el = doc.create_element("fresh")
    doc.root = el
    expect(doc.root.name).to eq("fresh")
    expect(doc.root.equal?(el)).to be(true)
  end
end

# libleptris 1.10.31 (#2593): LEPTRIS_PARSE_DROP_WS_TEXT reaches the
# streaming faces through stream_flags; the SAX feed applies the DOM
# areBlanks classification and emits empty CDATA sections as cdata("")
# events.
RSpec.describe "streaming DROP_WS_TEXT (1.10.31)" do
  let(:noblanks) { Leptris::XML::ParseOptions.noblanks }

  it "stream_flags forwards NOBLANKS and leaves DOM-only bits out" do
    expect(Leptris::XML::ParseOptions.stream_flags(noblanks))
      .to eq(Leptris::XML::ParseOptions::NOBLANKS)
    combined = Leptris::XML::ParseOptions.new(
      noblanks.flags | Leptris::XML::ParseOptions::SKIP_DUP_DETECTION
    )
    expect(Leptris::XML::ParseOptions.stream_flags(combined))
      .to eq(Leptris::XML::ParseOptions::NOBLANKS |
             Leptris::XML::ParseOptions::SKIP_DUP_DETECTION)
    expect(Leptris::XML::ParseOptions.stream_flags(
             Leptris::XML::ParseOptions.dtdattr)).to be_nil
  end

  it "pull with noblanks classifies blanks like the DOM parse" do
    xml = %(<a>\n  <b>x</b>\n</a>)
    events = Leptris::XML::Pull::Parser.parse(xml, options: noblanks)
      .each.to_a
    texts = events.select { |e| e.type == :text }.map(&:text)
    expect(texts).to eq(["x"])
    dom = Leptris::XML.parse(xml, options: noblanks)
    expect(dom.root.children.select(&:text?)).to be_empty
    expect(dom.root.first_element_child.content).to eq("x")
  end

  it "pull with noblanks keeps character-reference whitespace" do
    xml = %(<a><b/>&#32;<c/></a>)
    events = Leptris::XML::Pull::Parser.parse(xml, options: noblanks)
      .each.to_a
    texts = events.select { |e| e.type == :text }.map(&:text)
    expect(texts).to eq([" "])
    dom = Leptris::XML.parse(xml, options: noblanks)
    expect(dom.root.children.select(&:text?).map(&:content)).to eq([" "])
  end

  it "SAX recorder with noblanks emits empty CDATA and drops its blanks" do
    recorder = Leptris::XML::SAX::Recorder.open(options: noblanks)
    begin
      recorder.feed(%(<a>\n<![CDATA[]]>\n</a>), final: true)
      chars = []
      cdata = []
      recorder.each_event(:characters, :cdata) do |kind, _name, text, *|
        case kind
        when :characters then chars << text
        when :cdata then cdata << text
        end
      end
      expect(chars).to eq([])
      expect(cdata).to eq([""])
    ensure
      recorder.free
    end
  end
end
