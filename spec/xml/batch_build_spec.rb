# frozen_string_literal: true

require "spec_helper"
begin
  require "leptris/xml/native_layer"
rescue LoadError
end

# leptris/leptris#2609: Native.build_subtree(document, parent_addr, rows)
# and Native.build_document(rows) — the batch construction face. Rows
# are [kind, depth, name, text, attrs] (kind 0..4 or a symbol) marshaled
# into the engine's packed row blob and materialized in ONE crossing.
RSpec.describe "Native batch construction (leptris#2609)",
               if: defined?(Leptris::XML::NativeNode) &&
                   Leptris::XML::Native.respond_to?(:build_subtree) &&
                   (Leptris::XML.capabilities[:caps] & (1 << 25)).positive? do
  let(:rows) do
    [
      [:element, 0, "catalog", nil, [["version", "2"], ["lang", "en"]]],
      [:element, 1, "item", nil, [["id", "1"]]],
      [:text, 2, nil, "Title"],
      [:element, 2, "price", nil, [["cur", "EUR"]]],
      [:text, 3, nil, "9.99"],
      [:element, 1, "item", nil, [["id", "2"]]],
      [:text, 2, nil, "Another"],
      [:comment, 2, nil, " note "],
      [:cdata, 2, nil, "raw < & >"],
      [:pi, 1, "render", "fast"],
    ]
  end

  # The same tree built through the per-node public API (the oracle).
  def per_node_oracle
    oracle = Leptris::XML::Document.parse("<root><keep/></root>")
    root = oracle.root
    cat = oracle.create_element("catalog", "version" => "2", "lang" => "en")
    root.add_child(cat)
    i1 = oracle.create_element("item", "id" => "1")
    cat.add_child(i1)
    i1.add_child(oracle.create_text_node("Title"))
    price = oracle.create_element("price", "cur" => "EUR")
    i1.add_child(price)
    price.add_child(oracle.create_text_node("9.99"))
    i2 = oracle.create_element("item", "id" => "2")
    cat.add_child(i2)
    i2.add_child(oracle.create_text_node("Another"))
    i2.add_child(oracle.create_comment(" note "))
    i2.add_child(oracle.create_cdata("raw < & >"))
    cat.add_child(oracle.create_processing_instruction("render", "fast"))
    oracle
  end

  it "builds a subtree in one call and matches the per-node build" do
    doc = Leptris::XML::Document.parse("<root><keep/></root>")
    oracle = per_node_oracle
    root = nil
    expect { root = Leptris::XML::Native.build_subtree(doc, doc.root.c_address, rows) }
      .to change { doc.version }.by(1)
    expect(root).to be_a(Leptris::XML::NativeNode)
    expect(root.name).to eq("catalog")
    expect(root.attribute("version")).to eq("2")
    expect(root.attribute("lang")).to eq("en")
    expect(root.element_children.map(&:name)).to eq(%w[item item])
    expect(doc.to_xml).to eq(oracle.to_xml)
    # The existing child survived ahead of the appended subtree.
    expect(doc.root.element_children.map(&:name)).to eq(%w[keep catalog])
  end

  it "accepts Integer kinds and 4-element rows (attrs omitted)" do
    doc = Leptris::XML::Document.parse("<root/>")
    root = Leptris::XML::Native.build_subtree(
      doc, doc.root.c_address,
      [[0, 0, "a", nil], [1, 1, nil, "t"], [3, 1, nil, "c"]],
    )
    expect(root.name).to eq("a")
    expect(doc.root.to_xml).to eq("<root><a>t<!--c--></a></root>")
  end

  it "mints the registered consumer klass and its descendants" do
    doc = Leptris::XML::Document.parse("<root/>")
    klass = Class.new(Leptris::XML::NativeNode)
    doc.register_wrapper_klasses([klass])
    root = Leptris::XML::Native.build_subtree(
      doc, doc.root.c_address,
      [[:element, 0, "a", nil, nil],
       [:element, 1, "b", nil, nil],
       [:text, 2, nil, "x"]],
    )
    expect(root).to be_a(klass)
    expect(root.element_children.first).to be_a(klass)
    expect(root.element_children.first.name).to eq("b")
    expect(root.element_children.first.content).to eq("x")
  end

  it "builds a whole document with prolog and epilog nodes" do
    doc_rows = [
      [:comment, 0, nil, " prolog "],
      [:pi, 0, "xml-stylesheet", 'href="x.xsl"'],
      [:element, 0, "doc", nil, [["v", "1"]]],
      [:element, 1, "a", nil, nil],
      [:text, 2, nil, "one"],
      [:element, 1, "b", nil, nil],
      [:text, 2, nil, "two"],
      [:comment, 0, nil, " epilog "],
      [:pi, 0, "end", "ok"],
    ]
    doc = Leptris::XML::Native.build_document(doc_rows)
    expect(doc).to be_a(Leptris::XML::Document)
    expect(doc.version).to eq(0)
    expect(doc.root).to be_a(Leptris::XML::Element)
    expect(doc.root.name).to eq("doc")
    expect(doc.root["v"]).to eq("1")
    expect(doc.root.element_children.map(&:name)).to eq(%w[a b])
    expect(doc.root.element_children.first.content).to eq("one")
    expect(doc.to_xml(no_decl: true)).to eq(
      "<!-- prolog --><?xml-stylesheet href=\"x.xsl\"?>" \
      "<doc v=\"1\"><a>one</a><b>two</b></doc>" \
      "<!-- epilog --><?end ok?>",
    )
    # The root identity is the document's cached root wrapper.
    expect(doc.root).to equal(doc.root)
  end

  it "is atomic: an invalid table raises and leaves the tree unchanged" do
    doc = Leptris::XML::Document.parse("<root><keep/></root>")
    before = doc.to_xml
    [
      [[:element, 0, "a", nil, nil], [:element, 2, "b", nil, nil]], # depth jump
      [[:element, 1, "a", nil, nil]],                                  # first depth != 0
      [[:text, 0, nil, "x"], [:element, 0, "a", nil, nil]],          # leaf first
      [[:element, 0, "a", nil, nil], [:element, 1, "b", nil, [["k", "1"], ["k", "2"]]]], # dup attr
      [[:element, 0, "1bad", nil, nil]],                              # bad QName
      [[:element, 0, "", nil, nil]],                                  # empty name
      [[:element, 0, "a", nil, nil], [:pi, 1, "xml", "d"]],          # reserved PI target
      [[:element, 0, "a", nil, nil], [:text, 1, nil, "ok"], [:element, 2, "c", nil, nil]], # child of leaf
    ].each do |bad|
      expect { Leptris::XML::Native.build_subtree(doc, doc.root.c_address, bad) }
        .to raise_error(Leptris::XML::Error)
      expect(doc.to_xml).to eq(before)
      expect(doc.version).to eq(0)
    end
    # Malformed Ruby rows raise ArgumentError / TypeError before the
    # engine sees them.
    expect { Leptris::XML::Native.build_subtree(doc, doc.root.c_address, "nope") }
      .to raise_error(TypeError)
    expect { Leptris::XML::Native.build_subtree(doc, doc.root.c_address, [[:element, 0]]) }
      .to raise_error(ArgumentError)
    expect { Leptris::XML::Native.build_subtree(doc, doc.root.c_address, [[9, 0, "a", nil, nil]]) }
      .to raise_error(ArgumentError)
    expect { Leptris::XML::Native.build_subtree(doc, doc.root.c_address, [[:element, 0, "a", nil, "x"]]) }
      .to raise_error(TypeError)
    expect(doc.to_xml).to eq(before)
  end

  it "rejects invalid whole-document tables" do
    [
      [],                                                              # empty
      [[:comment, 0, nil, "only"]],                                    # no root
      [[:element, 0, "a", nil, nil], [:element, 0, "b", nil, nil]],    # two roots
      [[:text, 0, nil, "x"], [:element, 0, "a", nil, nil]],           # text at doc level
    ].each do |bad|
      expect { Leptris::XML::Native.build_document(bad) }
        .to raise_error(Leptris::XML::Error)
    end
  end

  it "enforces the readonly and freed document gates" do
    ro = Leptris::XML::Document.parse("<root/>", readonly: true)
    expect { Leptris::XML::Native.build_subtree(ro, ro.root.c_address, rows) }
      .to raise_error(Leptris::XML::ReadOnlyError)

    doc = Leptris::XML::Document.parse("<root/>")
    addr = doc.root.c_address
    doc.free
    expect { Leptris::XML::Native.build_subtree(doc, addr, rows) }
      .to raise_error(Leptris::XML::UseAfterFreeError)
  end
end
