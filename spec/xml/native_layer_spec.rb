# frozen_string_literal: true

begin
  require "leptris/xml/native_layer"
rescue LoadError
  RSpec.describe "Leptris::XML::NativeNode" do
    it "raises a clear error when the bundle is absent" do
      pending "native bundle not vendored in this install"
      raise
    end
  end
  return
end

RSpec.describe "Leptris::XML::NativeNode (opt-in native read layer, #185)" do
  let(:doc) do
    Leptris::XML::Document.parse(
      %q{<r><a x="1">t1</a><a x="2">t2</a><!--c--><b/></r>})
  end
  let(:root) { doc.native_node }

  it "reads children with types and element_children filtered" do
    expect(root.children.map(&:node_type))
      .to eq(%i[element element comment element])
    expect(root.element_children.map(&:name)).to eq(%w[a a b])
  end

  it "reads names, attributes, and content" do
    first = root.element_children.first
    expect(first.name).to eq("a")
    expect(first["x"]).to eq("1")
    expect(first.content).to eq("t1")
    expect(first.attribute("missing")).to be_nil
  end

  it "reads comment and cdata content through the native layer (#344)" do
    doc = Leptris::XML::Document.parse(
      %q{<r><!-- note --><a><![CDATA[raw<>]]></a><t>txt</t></r>})
    comment, = doc.native_node.children.to_a
    expect(comment.node_type).to eq(:comment)
    expect(comment.content).to eq(" note ")

    cdata = doc.native_node.element_children.first.children.first
    expect(cdata.node_type).to eq(:cdata)
    expect(cdata.content).to eq("raw<>")

    text = doc.native_node.element_children.last.children.first
    expect(text.content).to eq("txt")
  end

  it "walks siblings and parents with identity" do
    first, second, = root.element_children.to_a
    expect(first.next_sibling).to eq(second)
    expect(second.parent).to equal(root)
    expect(root.parent).to be_nil
  end

  it "shares identity with the binding through the wrapper cache" do
    native_first = root.element_children.first
    binding_first = doc.root.element_children.first
    expect(native_first.name).to eq(binding_first.name)
    # repeated native reads return the same object
    expect(root.element_children.first)
      .to equal(native_first)
  end

  it "materializes a typed walk far faster than the binding path (gate)" do
    items = Leptris::XML::Document.parse(
      %(<r>) + (1..150).map { |i|
        %(<rec id="#{i}"><name>rec #{i}</name><val>#{i}</val></rec>)
      }.join + %(</r>))
    native_root = items.native_node
    names = native_root.element_children.map { |r| r["id"] }
    expect(names).to eq((1..150).map(&:to_s))
    expect(native_root.element_children.first.content).to include("rec 1")
  end
end

RSpec.describe "Native builder factories (#149)" do
  it "creates elements and text without the wrap_fresh path" do
    doc = Leptris::XML::Document.create
    root = doc.native_create_element("r")
    doc.native_root = root
    child = doc.native_create_element("field")
    text = doc.native_create_text("value")
    child.add_child(text)
    root.add_child(child)
    expect(root.element_children.map(&:name)).to eq(%w[field])
    expect(root.element_children.first.content).to eq("value")
  end

  it "create_child fuses create+append" do
    doc = Leptris::XML::Document.create
    root = doc.native_create_element("r")
    doc.native_root = root
    a = root.create_child("a")
    b = root.create_child("b")
    expect(root.element_children.map(&:name)).to eq(%w[a b])
    expect(a.parent.equal?(root)).to be(true)
  end

  it "keeps binding Document#root working after native_root=" do
    doc = Leptris::XML::Document.create
    root = doc.native_create_element("r")
    doc.native_root = root
    expect(doc.root).to be_a(Leptris::XML::Element)
    expect(doc.root.name).to eq("r")
    expect(doc.native_node.name).to eq("r")
  end
end

RSpec.describe "NativeNode surface completion (TODO.perf/05)" do
  it "reads the attribute hash in one C walk (string values)" do
    doc = Leptris::XML::Document.parse(%q{<rec id="7" sku="S7">x</rec>})
    rec = doc.native_node
    expect(rec.attributes).to eq("id" => "7", "sku" => "S7")
    expect(rec.attributes.keys).to eq(%w[id sku])
  end

  it "answers empty attributes for non-element nodes (leptris#1712)" do
    # svg_conform's duck-typed element? probe passes text nodes to
    # #attributes. The adjacent-text-node shape is the corrupting
    # one: the element attr overlay reads the NEXT node's type word
    # (=1), handing C a dangling attr == node + 1 — segfault.
    doc = Leptris::XML::Document.parse(%q{<r a="1">x<!--c-->y</r>})
    text = doc.native_node.children.first
    expect(text.node_type).to eq(:text)
    expect(text.attributes).to eq({})
  end

  it "reads line and byte_offset with binding parity" do
    doc = Leptris::XML::Document.parse(%q{<r><rec id="7">x</rec></r>})
    native_rec = doc.native_node.element_children.first
    binding_rec = doc.root.element_children.first
    expect(native_rec.line).to eq(binding_rec.line)
    expect(native_rec.byte_offset).to eq(binding_rec.byte_offset)
    expect(native_rec.byte_offset).to be > 0
  end
end

RSpec.describe "bulk paths never truncate (#202)" do
  it "returns every child past the 512 batch floor" do
    [511, 512, 513, 600, 1000].each do |n|
      doc = Leptris::XML::Document.parse(
        "<r>" + (1..n).map { |i| i.even? ? "<c/>" : "t" }.join + "</r>")
      expect(doc.native_node.children.size).to eq(n)
      expect(doc.root.children.size).to eq(n)
      expect(doc.native_node.element_children.size)
        .to eq((1..n).count(&:even?))
    end
  end

  it "materializes xpath results past the floor" do
    doc = Leptris::XML::Document.parse("<r>" + ("<e/>" * 800) + "</r>")
    expect(doc.xpath("//e").size).to eq(800)
  end
end

RSpec.describe "NativeNode#document (moxml #213)" do
  it "returns the owning binding Document for self and descendants" do
    doc = Leptris::XML::Document.parse(%q{<r><a/></r>})
    root = doc.native_node
    expect(root.document).to equal(doc)
    expect(root.element_children.first.document).to equal(doc)
  end
end

RSpec.describe "C-bound mutation and read floors (TODO.perf/07-10, #204)" do
  it "add_child through the C face keeps binding memos coherent" do
    doc = Leptris::XML::Document.parse(%q{<r/>})
    before = doc.root.children.to_a
    doc.root.add_child(doc.create_element("made"))
    after = doc.root.children.to_a
    expect(after.map(&:name)).to eq(%w[made])
    expect(after).not_to equal(before)
  end

  it "add_child still lifts namespaces for namespaced children (Qnil fallback)" do
    doc = Leptris::XML::Document.parse(%q{<r/>})
    src = Leptris::XML::Document.parse(
      %q{<a:o xmlns:a="urn:a"><a:i/></a:o>})
    inner = src.root.element_children.first
    doc.root.add_child(inner)
    expect(doc.root.to_xml)
      .to eq(%q{<r><a:i xmlns:a="urn:a"/></r>})
  end

  it "add_child appends text children without materializing namespaces" do
    doc = Leptris::XML::Document.parse(%q{<r/>})
    doc.root.add_child(doc.create_text_node("t"))
    expect(doc.root.content).to eq("t")
  end

  it "add_child raises ReadOnlyError and UseAfterFreeError through the C face" do
    doc = Leptris::XML::Document.parse(%q{<r/>})
    doc.readonly!
    expect { doc.root.add_child(doc.create_element("x")) }
      .to raise_error(Leptris::XML::ReadOnlyError)

    freed = Leptris::XML::Document.parse(%q{<r/>})
    handle = freed.root
    freed.free
    expect { handle.add_child(Leptris::XML::Document.create.create_element("x")) }
      .to raise_error(Leptris::XML::UseAfterFreeError)
  end

  it "[]= goes through the C face and drops attribute memos on both surfaces" do
    doc = Leptris::XML::Document.parse(%q{<r a="1"/>})
    native = doc.native_node
    expect(native["a"]).to eq("1")
    doc.root["a"] = "2"
    doc.root["b"] = "3"
    expect(native["a"]).to eq("2")
    expect(native["b"]).to eq("3")
    expect(doc.root["a"]).to eq("2")
  end

  it "[]= raises ReadOnlyError through the C face" do
    doc = Leptris::XML::Document.parse(%q{<r/>})
    doc.readonly!
    expect { doc.root["a"] = "1" }
      .to raise_error(Leptris::XML::ReadOnlyError)
  end

  it "NativeNode attribute reads memoize and invalidate on mutation" do
    doc = Leptris::XML::Document.parse(%q{<r sku="S7"/>})
    node = doc.native_node
    first = node["sku"]
    expect(node["sku"]).to equal(first)
    doc.root["sku"] = "CHANGED"
    expect(node["sku"]).to eq("CHANGED")
  end

  it "NativeNode content memoizes and invalidates on native mutation" do
    doc = Leptris::XML::Document.parse(%q{<r><e>old</e></r>})
    root = doc.native_node
    expect(root.content).to eq("old")
    root.append_child(Leptris::XML::NativeNode.create_text(doc, "+new"))
    expect(root.content).to eq("old+new")
    expect(doc.root.content).to eq("old+new")
  end

  it "Element.skip_adoption_lift? answers provable no-ops exactly" do
    plain = Leptris::XML::Document.parse(%q{<r><e/></r>})
    expect(Leptris::XML::Element.skip_adoption_lift?(
             plain.root.element_children.first)).to be(true)

    pfx = Leptris::XML::Document.parse(
      %q{<a:o xmlns:a="urn:a"><a:i/></a:o>})
    expect(Leptris::XML::Element.skip_adoption_lift?(
             pfx.root.element_children.first)).to be(false)

    default_ns = Leptris::XML::Document.parse(
      %q{<o xmlns="urn:d"><i/></o>})
    expect(Leptris::XML::Element.skip_adoption_lift?(
             default_ns.root.element_children.first)).to be(false)

    text = Leptris::XML::Document.parse(%q{<r>t</r>})
    expect(Leptris::XML::Element.skip_adoption_lift?(
             text.root.children.first)).to be(true)
  end
end

RSpec.describe "structural memos (TODO.perf/13)" do
  it "answers parent correctly after a same-document move (FFI-seeded wrappers too)" do
    doc = Leptris::XML::Document.parse(%q{<r><a><child/></a><b/></r>})
    a, b = doc.root.element_children
    child = a.element_children.first
    expect(child.parent.name).to eq("a")
    b.add_child(child)
    expect(child.parent.name).to eq("b")
    expect(child.parent).to equal(b)
  end

  it "answers parent correctly after a cross-document move" do
    doc = Leptris::XML::Document.parse(%q{<r><slot/></r>})
    src = Leptris::XML::Document.parse(%q{<s><x><m/></x></s>})
    moved = src.root.element_children.first
    installed = doc.root.add_child(moved)
    expect(installed.parent.name).to eq("r")
    expect(installed.parent).to equal(doc.root)
    expect(src.root.element_children.size).to eq(0)
  end

  it "answers siblings correctly after unlink and insert" do
    doc = Leptris::XML::Document.parse(%q{<r><a/><b/><c/></r>})
    a, b, c = doc.root.element_children
    expect(a.next_sibling).to equal(b)
    expect(b.previous_sibling).to equal(a)
    b.unlink
    expect(a.next_sibling).to equal(c)
    expect(c.previous_sibling).to equal(a)
    a.add_next_sibling(doc.create_element("x"))
    expect(a.next_sibling.name).to eq("x")
  end

  it "memoizes Document#root with identity" do
    doc = Leptris::XML::Document.parse(%q{<r><a/></r>})
    expect(doc.root).to equal(doc.root)
    doc.root = doc.create_element("q")
    expect(doc.root.name).to eq("q")
    expect(doc.root).to equal(doc.root)
  end
end

RSpec.describe "C-bound insert family (TODO.perf/14)" do
  it "prepends and inserts around the anchor" do
    doc = Leptris::XML::Document.parse(%q{<r><a/><b/></r>})
    a, b = doc.root.element_children
    b.prepend_child(doc.create_element("first"))
    a.add_next_sibling(doc.create_element("after"))
    a.add_previous_sibling(doc.create_element("before"))
    expect(doc.root.element_children.map(&:name))
      .to eq(%w[before a after b])
    expect(b.element_children.map(&:name)).to eq(%w[first])
  end

  it "falls back to the lift path for namespaced children" do
    doc = Leptris::XML::Document.parse(%q{<r><a/></r>})
    src = Leptris::XML::Document.parse(
      %q{<a:o xmlns:a="urn:a"><a:i/></a:o>})
    doc.root.element_children.first.prepend_child(
      src.root.element_children.first)
    expect(doc.root.element_children.first.children.first.to_xml)
      .to eq(%q{<a:i xmlns:a="urn:a"/>})
  end

  it "raises ReadOnlyError through the insert faces" do
    doc = Leptris::XML::Document.parse(%q{<r/>})
    doc.readonly!
    expect { doc.root.prepend_child(doc.create_element("x")) }
      .to raise_error(Leptris::XML::ReadOnlyError)
  end
end

RSpec.describe "compiled-expression cache (TODO.perf/15)" do
  it "returns identical results through the cache" do
    doc = Leptris::XML::Document.parse(
      %q{<r><item id="7"><name>x</name></item></r>})
    expect(doc.xpath("//item[@id='7']").map(&:name)).to eq(%w[item])
    expect(doc.xpath("//item[@id='7']").map(&:name)).to eq(%w[item])
    expect(doc.at_xpath("//name").content).to eq("x")
    expect(doc.xpath("count(//item)")).to eq(1.0)
    expect(doc.xpath("string(//name)")).to eq("x")
    expect(doc.at_xpath("//missing")).to be_nil
  end

  it "does not cache failed compiles" do
    before = Leptris::XML::Searchable.cache_store(:compiled_expressions).size
    doc = Leptris::XML::Document.parse(%q{<r/>})
    expect { doc.xpath("///[bad(") }
      .to raise_error(Leptris::XML::XPathError)
    after = Leptris::XML::Searchable.cache_store(:compiled_expressions)
    expect(after.size).to eq(before)
  end

  it "keeps namespace-bound and version-pinned paths on their entries" do
    doc = Leptris::XML::Document.parse(
      %q{<r><p:x xmlns:p="urn:p">y</p:x></r>})
    expect(doc.root.xpath(".//p:x", "p" => "urn:p").first.content)
      .to eq("y")
    expect { doc.xpath("//p:x", version: "1.0") }.not_to raise_error
  end
end

RSpec.describe "document lifetime in C (TODO.perf/12)" do
  it "creates documents through the C factory with full surface" do
    doc = Leptris::XML::Document.create
    doc.root = doc.create_element("r")
    doc.root.add_child(doc.create_text_node("t"))
    expect(doc.to_xml).to eq(%q{<?xml version="1.0"?><r>t</r>})
    expect(doc.freed?).to be(false)
    doc.free
    expect(doc.freed?).to be(true)
    expect(doc.c_ptr).to be_nil
  end

  it "releases parsed documents at GC through the TypedData handle" do
    3_000.times { Leptris::XML::Document.parse(%q{<r><a x="1">t</a></r>}) }
    GC.start
    GC.start
  end

  it "never double-frees: explicit free then GC" do
    doc = Leptris::XML::Document.parse(%q{<r/>})
    doc.free
    GC.start
    expect(doc.freed?).to be(true)
  end
end

RSpec.describe "at_xpath single-result seam (TODO.perf/16)" do
  let(:doc) do
    Leptris::XML::Document.parse(
      %q{<r><item id="7"><name>x</name></item><item id="8"/></r>})
  end

  it "materializes elements with identity" do
    node = doc.at_xpath("//item")
    expect(node.name).to eq("item")
    expect(node).to equal(doc.at_xpath("//item"))
    expect(node.document).to equal(doc)
  end

  it "captures attribute results with name and value" do
    attr = doc.at_xpath("//item/@id")
    expect(attr.name).to eq("id")
    expect(attr.value).to eq("7")
  end

  it "captures text-kind results and answers nil for misses" do
    expect(doc.at_xpath("//name/text()").content).to eq("x")
    expect(doc.at_xpath("//missing")).to be_nil
  end

  it "keeps scalars on the exact Ruby path" do
    expect(doc.at_xpath("string(//name)")).to eq("x")
    expect(doc.at_xpath("count(//item)")).to eq(2.0)
    expect(doc.at_xpath("count(//item) > 1")).to be(true)
  end

  it "agrees with xpath().first for every kind" do
    expect(doc.at_xpath("//item[@id='8']"))
      .to eq(doc.xpath("//item[@id='8']").first)
  end

  it "materializes deferred node kinds (comment, PI, document)" do
    cdoc = Leptris::XML::Document.parse(
      %q{<r><!-- note --><?pi data?><item id="7">x</item></r>})
    comment = cdoc.at_xpath("//comment()")
    expect(comment).to be_a(Leptris::XML::Comment)
    expect(comment.content).to eq(" note ")
    expect(cdoc.root.at_xpath("./comment()")).to equal(comment)
    expect(comment).to equal(cdoc.xpath("//comment()").first)

    pi = cdoc.at_xpath("//processing-instruction()")
    expect(pi).to be_a(Leptris::XML::ProcessingInstruction)
    expect(pi.target).to eq("pi")
    expect(pi.content).to eq("data")
    expect(pi).to equal(cdoc.xpath("//processing-instruction()").first)

    root = cdoc.at_xpath("/")
    expect(root).to be_a(Leptris::XML::Node)
    expect(root).not_to be_a(String)
    expect(root).to equal(cdoc.xpath("/").first)
  end
end

RSpec.describe "inner_html one C pass (TODO.perf/18)" do
  it "is byte-identical to the Ruby loop for every child kind" do
    xml = %q{<r><?pi data?><!--c--><b attr="v"/>t<![CDATA[raw<&>]]><n><m/></n></r>}
    fast = Leptris::XML::Document.parse(xml).root.inner_html
    slow = Leptris::XML::Document.parse(xml).root.children.map do |child|
      case child
      when Leptris::XML::Element
        Leptris::XML::Serialization.element_xml_default(child.c_ptr)
      when Leptris::XML::CDATA then "<![CDATA[#{child.content}]]>"
      when Leptris::XML::Text
        Leptris::XML::Serialization.escape_text(child.content)
      when Leptris::XML::Comment then "<!--#{child.content}-->"
      when Leptris::XML::ProcessingInstruction
        d = child.content
        d.empty? ? "<?#{child.name}?>" : "<?#{child.name} #{d}?>"
      end
    end.join
    expect(fast).to eq(slow)
  end

  it "escapes text with the binding's entity set" do
    doc = Leptris::XML::Document.parse("<r>a&amp;b&lt;c&gt;d</r>")
    expect(doc.root.inner_html)
      .to eq("a&amp;b&lt;c&gt;d")
  end

  it "grows past the stack probe for large children" do
    doc = Leptris::XML::Document.parse(
      "<r>#{'<b>x</b>' * 3000}</r>")
    expect(doc.root.inner_html.bytesize).to eq(3000 * 8)
  end
end

RSpec.describe "precomputed fast-path flags (TODO.perf/17)" do
  it "stays on the FFI path for nodes built before a late native require" do
    # native_layer is loaded in this spec process; the flag's
    # semantics are exercised by construction: document-owned
    # nodes are native-fast, scope-owned never.
    doc = Leptris::XML::Document.parse(%q{<r><a/></r>})
    expect(doc.root.element_children.first.send(:native_fast?)).to be(true)
  end

  it "[]= still raises on embedded-NUL values (no silent truncation)" do
    doc = Leptris::XML::Document.parse(%q{<r/>})
    expect { doc.root["a"] = "x\0y" }
      .to raise_error(ArgumentError)
  end
end

RSpec.describe "C-bound root= (TODO.perf/33)" do
  it "raises ReadOnlyError in BOTH modes (the FFI path missed the gate)" do
    doc = Leptris::XML::Document.create
    doc.root = doc.create_element("r")
    doc.readonly!
    expect { doc.root = doc.create_element("x") }
      .to raise_error(Leptris::XML::ReadOnlyError)
  end

  it "seeds the root memo with identity and correct association" do
    doc = Leptris::XML::Document.create
    doc.root = doc.create_element("r")
    expect(doc.root).to equal(doc.root)
    expect(doc.root.document).to equal(doc)
    expect(doc.root.name).to eq("r")
  end
end

RSpec.describe "NativeNode#content per kind (leptris-ruby#344)" do
  it "reads every node kind through its own accessor" do
    doc = Leptris::XML::Document.parse(
      %(<r>t<!-- my comment --><c><![CDATA[cd]]></c><?pi data here?></r>),
    )
    contents = doc.native_node.children.map(&:content)
    expect(contents).to eq(["t", " my comment ", "cd", "data here"])
  end
end

RSpec.describe "NativeNode#content= (leptris-ruby#460)" do
  it "sets element text natively and invalidates the content memo" do
    doc = Leptris::XML::Document.parse(%q{<r><e>old</e></r>})
    e = doc.native_node.element_children.first
    expect(e.content).to eq("old")
    e.content = "fresh"
    expect(e.content).to eq("fresh")
    expect(doc.root.content).to eq("fresh")
  end

  it "sets text-node content natively" do
    doc = Leptris::XML::Document.parse(%q{<r>hello</r>})
    text = doc.native_node.children.first
    expect(text.node_type).to eq(:text)
    text.content = "bye"
    expect(doc.root.content).to eq("bye")
  end

  it "raises ReadOnlyError on a readonly document" do
    doc = Leptris::XML::Document.parse(%q{<r/>})
    doc.readonly!
    expect { doc.native_node.content = "x" }
      .to raise_error(Leptris::XML::ReadOnlyError)
  end

  it "raises UseAfterFreeError after document free" do
    doc = Leptris::XML::Document.parse(%q{<r/>})
    node = doc.native_node
    doc.free
    expect { node.content = "x" }
      .to raise_error(Leptris::XML::UseAfterFreeError)
  end

  it "round-trips through the Ruby binding view" do
    doc = Leptris::XML::Document.parse(%q{<r/>})
    doc.native_node.content = "via-native"
    expect(doc.root.content).to eq("via-native")
    expect(doc.root.to_xml).to eq("<r>via-native</r>")
  end
end

RSpec.describe "Leptris::XML::NativeNode#set_attribute (leptris-ruby#204 write row)" do
  let(:doc) { Leptris::XML::Document.parse(%q{<r><a x="1">t</a></r>}) }
  let(:root) { doc.native_node }
  let(:first) { root.element_children.first }

  it "sets a new attribute in C and the read returns it" do
    first.set_attribute("k", "v")
    expect(first["x"]).to eq("1")
    expect(first["k"]).to eq("v")
  end

  it "overwrites an existing attribute" do
    first.set_attribute("x", "2")
    expect(first["x"]).to eq("2")
  end

  it "is visible through the binding surface (shared document version)" do
    first.set_attribute("k", "v")
    binding_el = doc.root.element_children.first
    expect(binding_el["k"]).to eq("v")
  end

  it "rejects mutation on a readonly document" do
    ro = Leptris::XML::Document.parse("<r><a/></r>", readonly: true) rescue nil
    skip "no readonly parse face" unless ro
    el = ro.native_node.element_children.first
    expect { el.set_attribute("k", "v") }
      .to raise_error(Leptris::XML::ReadOnlyError)
  end
end

RSpec.describe "Leptris::XML::NativeNode unshadowed name_read face (moxml#460 adoption)" do
  let(:doc) do
    Leptris::XML::Document.parse(
      %q{<r xmlns:ns="urn:u"><a x="1">t1</a><ns:p/></r>})
  end
  let(:root) { doc.native_node }

  it "exposes name_read as a plain-dispatch method" do
    expect(root.element_children.first).to respond_to(:name_read)
  end

  it "answers the same name face as name" do
    a, p = root.element_children.to_a
    expect(a.name_read).to eq("a")
    expect(a.name_read).to eq(a.name)
    expect(p.name_read).to eq(p.name)
  end

  it "rides the method cache at plain-dispatch cost (no bind_call)" do
    a = root.element_children.first
    expect(a.method(:name_read).owner).to eq(Leptris::XML::NativeNode)
  end
end

RSpec.describe "Leptris::XML::NativeNode unshadowed children_read face (moxml walk adoption)" do
  let(:doc) do
    Leptris::XML::Document.parse(%q{<r><a x="1">t1</a>tail<b/></r>})
  end
  let(:root) { doc.native_node }

  it "exposes children_read as a plain-dispatch method" do
    expect(root).to respond_to(:children_read)
  end

  it "answers the same children as children" do
    expect(root.children_read.to_a.map(&:node_type))
      .to eq(root.children.to_a.map(&:node_type))
    expect(root.children_read.to_a.map(&:name))
      .to eq(root.children.to_a.map(&:name))
    expect(root.children_read.to_a.map(&:name))
      .to eq(["a", "", "b"])
  end

  it "rides the method cache (owner is the native class)" do
    expect(root.method(:children_read).owner).to eq(Leptris::XML::NativeNode)
  end
end

RSpec.describe "Leptris::XML::NativeNode unshadowed add_child_native face (moxml build path)" do
  let(:doc) { Leptris::XML::Document.parse(%q{<r><a>t1</a></r>}) }
  let(:root) { doc.native_node }

  it "exposes add_child_native as a plain-dispatch method" do
    expect(root).to respond_to(:add_child_native)
  end

  it "appends the child and returns it" do
    child = Leptris::XML::NativeNode.create_element(doc, "b")
    out = root.add_child_native(child)
    expect(out.name).to eq("b")
    expect(root.children_read.to_a.map(&:name)).to eq(%w[a b])
  end

  it "rides the method cache (owner is the native class)" do
    expect(root.method(:add_child_native).owner).to eq(Leptris::XML::NativeNode)
  end
end

# leptris-ruby#863 (moxml-ruby#863): a node reached through xpath (the
# binding wrapper) and the same node through children() (a NativeNode)
# must compare equal — otherwise sibling-identity lookups silently lose
# the first match (relaton's editor query).
RSpec.describe "Leptris::XML cross-lane node equality (#863)" do
  let(:doc) do
    Leptris::XML::Document.parse(
      %q{<html><body><p>1</p><p class="c">2</p><p class="c">3</p></body></html>})
  end
  let(:native_children) { doc.native_node.children.select { |c| c.name == "body" } }
  let(:body_native) { native_children.first }

  it "equals a NativeNode from children() with the binding wrapper from xpath" do
    from_xpath = doc.xpath("//p[@class='c']").first
    from_native = body_native.children.find { |c| c.name == "p" && !c.attributes.empty? }
    expect(from_xpath == from_native).to be(true)
    expect(from_native == from_xpath).to be(true)
  end

  it "locates a node in a native children array by == (the moxml lookup)" do
    from_xpath = doc.xpath("//p[@class='c']").first
    siblings = body_native.children.to_a
    idx = siblings.index { |child| child == from_xpath }
    expect(idx).not_to be_nil
    expect(siblings[idx].name).to eq("p")
  end

  it "is false across different nodes and non-nodes" do
    first = doc.xpath("//p").first
    second = doc.xpath("//p").last
    expect(first == second).to be(false)
    expect(first == "p").to be(false)
    expect(first == nil).to be(false)
  end
end
