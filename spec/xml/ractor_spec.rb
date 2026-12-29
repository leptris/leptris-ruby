# frozen_string_literal: true

require "spec_helper"

# Ractor (actor-model) support: each ractor owns its documents
# end-to-end — parse, XPath, XSLT, descriptor materialization — with
# no shared mutable state crossing ractor boundaries. The engine's
# global structures (root-doc map, arena retain pool) are
# mutex-synchronized; the native ext declares ractor safety and its
# class caches are GC-marked immortals.
# ffi's aarch64-mingw-ucrt attach path wraps every attached
# function in an un-shareable Proc (libffi #905 workaround); its
# Library#freeze redemption (engaged from ffi.rb on that platform)
# needs Ractor.shareable_proc, which Ruby < 3.5 lacks. Attached
# calls from child ractors are therefore impossible there — skip
# until the runtime catches up; every other platform runs these.
RSpec.describe "Ractor support",
  if: defined?(Ractor) &&
      !(RUBY_PLATFORM == "aarch64-mingw-ucrt" &&
        !defined?(Ractor.shareable_proc)) do
  # Resolve the autoload tree in the MAIN ractor first: a child
  # ractor's autoload request is serviced by main, and a main
  # blocked in Ractor#take is not schedulable — under load that
  # pairing wedges (CRuby ractor-barrier race). One parse pulls
  # Document/Element/Node/Searchable/XPath in; the constants below
  # are the faces the worker examples reach directly.
  before(:all) do
    Leptris::XML.parse("<warm/>")
    [
      Leptris::XML::XSLT, Leptris::XML::XSD, Leptris::XML::RelaxNG,
      Leptris::XML::Schematron, Leptris::XML::SAX,
      Leptris::XML::SAX::Recorder, Leptris::XML::Iterparse,
      Leptris::XML::Pull, Leptris::XML::Diff, Leptris::XML::Descriptor,
      Leptris::XML::DTD, Leptris::XML::DocumentFragment,
      Leptris::XML::CssToXPath, Leptris::XML::FFI,
      Leptris::XML::Document, Leptris::XML::Builder,
      Leptris::HTML, Leptris::HTML5
    ].each(&:to_s)
  end

  def take(r)
    r.respond_to?(:value) ? r.value : r.take
  end

  let(:xml) do
    %(<catalog version="2.0">) +
      (1..50).map { |i|
        %(<item id="#{i}"><name>Item #{i}</name><price>#{i}.99</price></item>)
      }.join + %(</catalog>)
  end

  def parse_and_sum(src)
    Ractor.new(src) do |s|
      doc = Leptris::XML.parse(s)
      total = 0
      doc.root.element_children.each do |item|
        total += item["id"].to_i
        total += item.element_children.first.content.bytesize
      end
      [total, doc.root["version"]]
    end
  end

  it "parses and reads in parallel ractors with correct results" do
    results = 4.times.map { parse_and_sum(xml) }.map { |r| take(r) }
    expect(results).to all(be_an(Array))
    expect(results.map(&:first).uniq).to eq([results.first.first])
    expect(results.first.first).to eq((1..50).sum { |i| i + "Item #{i}".bytesize })
    expect(results.map(&:last).uniq).to eq(["2.0"])
  end

  it "isolates mutations across ractors" do
    racts = 4.times.map do |i|
      Ractor.new(xml, i) do |s, n|
        doc = Leptris::XML.parse(s)
        doc.root["mutated"] = n.to_s
        doc.root["mutated"]
      end
    end
    expect(racts.map { |r| take(r) }.uniq.length).to eq(4)
  end

  it "runs XPath in ractors" do
    r = Ractor.new(xml) do |s|
      doc = Leptris::XML.parse(s)
      doc.xpath("//item[price > 25]/@id").map(&:to_s).sort
    end
    expect(take(r)).to eq((25..50).map(&:to_s))
  end

  # leptris-ruby#809: the lazy NodeSet's shared releaser was a Method
  # constant — not Ractor-shareable — so a worker Ractor's doc.xpath
  # raised Ractor::IsolationError on the FFI-only lane (NATIVE_FAST
  # undefined: the ruby-platform gem install). The lane is chosen at
  # require time, so the probe runs its own ruby forced onto the FFI
  # surface, where the lazy NodeSet takes the AutoPointer branch.
  # Ruby >= 4.0 only: worker-Ractor finalizer GC (the AutoPointer and
  # document finalizers) is sound from 4.0 on (see
  # ractor_xpath_cache_spec).
  it "builds a lazy FFI-lane NodeSet inside a ractor" do
    skip "worker-Ractor finalizers need Ruby >= 4.0" if RUBY_VERSION < "4.0"
    require "open3"
    ruby = File.join(RbConfig::CONFIG["bindir"],
                     RbConfig::CONFIG["ruby_install_name"])
    lib = File.expand_path("../../lib", __dir__)
    probe = <<~RUBY
      require "leptris"
      raise "expected the FFI lane" if defined?(Leptris::XML::NATIVE_FAST)
      Leptris::XML.parse("<warm/>")
      [Leptris::XML::NodeSet, Leptris::XML::XPath, Leptris::XML::Searchable,
       Leptris::XML::FFI, Leptris::XML::Document].each(&:to_s)
      worker = Ractor.new do
        answer = -> {
          doc = Leptris::XML.parse("<r><e/><e/></r>")
          set = doc.xpath("//e")
          [set.size, set.to_a.map(&:name), set.first.name]
        }.call
        GC.start # finalize the AutoPointer on this ractor's thread
        answer
      end
      result = worker.respond_to?(:value) ? worker.value : worker.take
      puts result.inspect
    RUBY
    env = { "LEPTRIS_LIB_PATH" => ENV["LEPTRIS_LIB_PATH"],
            "LEPTRIS_NO_NATIVE" => "1" }.compact
    out, err, status = Open3.capture3(env, ruby, "-I", lib, "-e", probe)
    expect(status).to be_success, err
    expect(out.strip).to eq("[2, [\"e\", \"e\"], \"e\"]")
  end

  it "frees documents through GC inside a ractor" do
    r = Ractor.new do
      50.times do
        doc = Leptris::XML.parse("<r>#{'x' * 1000}</r>")
        raise "wrong name #{doc.root.name}" unless doc.root.name == "r"
      end
      GC.start
      :done
    end
    expect(take(r)).to be(:done)
    GC.start # finalizer drain on the main side too
  end

  it "serializes documents and elements in ractors" do
    main_doc = Leptris::XML.parse(xml)
    expected = [
      main_doc.root.to_xml,
      main_doc.root.to_xml(indent: 2),
      main_doc.root.to_xml(expand_empty: true),
      main_doc.root.to_xml(indent_text: "  ", indent: 1),
      main_doc.root.to_html,
      main_doc.root.canonicalize,
      main_doc.root.inner_html,
      main_doc.to_xml,
      main_doc.to_xml(indent: 2),
      main_doc.to_xml(indent: 2, indent_text: "\t"),
      main_doc.to_xml(indent: 2, indent_text: true),
      main_doc.to_html,
      main_doc.to_html(indent: 2),
      main_doc.canonicalize,
    ]
    r = Ractor.new(xml) do |s|
      doc = Leptris::XML.parse(s)
      [
        doc.root.to_xml,
        doc.root.to_xml(indent: 2),
        doc.root.to_xml(expand_empty: true),
        doc.root.to_xml(indent_text: "  ", indent: 1),
        doc.root.to_html,
        doc.root.canonicalize,
        doc.root.inner_html,
        doc.to_xml,
        doc.to_xml(indent: 2),
        doc.to_xml(indent: 2, indent_text: "\t"),
        doc.to_xml(indent: 2, indent_text: true),
        doc.to_html,
        doc.to_html(indent: 2),
        doc.canonicalize,
      ]
    end
    expect(take(r)).to eq(expected)
  end

  it "exposes the installed child-klass map to ractors" do
    skip unless defined?(Leptris::XML::NativeNode)

    element_klass = Class.new(Leptris::XML::NativeNode)
    element_klass.install_child_klasses([element_klass, nil, nil, nil, nil])
    r = Ractor.new(element_klass) do |k|
      k.instance_variable_get(:@nn_child_klasses).first
    end
    expect(take(r)).to equal(element_klass)
  end

  it "mints klass-propagating children inside a ractor" do
    skip unless defined?(Leptris::XML::NativeNode)

    element_klass = Class.new(Leptris::XML::NativeNode)
    element_klass.install_child_klasses([element_klass, nil, nil, nil, nil])
    r = Ractor.new([%(<r><e a="1"/><e/></r>), element_klass]) do |s, k|
      doc = Leptris::XML::Document.parse(s)
      root = k.from(doc, doc.native_node)
      root.children.all? { |c| c.instance_of?(k) }
    end
    expect(take(r)).to be(true)
  end

  # Ractor audit: every public face the binding ships must work from a
  # non-main Ractor — including the paths that memoize (CSS
  # translation, namespace-binding sets, SAX kind templates, the
  # capability descriptor), which previously stored their caches in
  # shared constants / module ivars unreadable from workers.
  it "translates CSS selectors inside a ractor" do
    r = Ractor.new(xml) do |s|
      doc = Leptris::XML.parse(s)
      [doc.at_css("item")["id"], doc.css("item").size]
    end
    expect(take(r)).to eq(["1", 50])
  end

  it "evaluates namespace-bound XPath inside a ractor" do
    ns_xml = %(<r xmlns:x="urn:x"><x:c>1</x:c><x:c>2</x:c></r>)
    r = Ractor.new(ns_xml) do |s|
      doc = Leptris::XML.parse(s)
      [doc.xpath("//x:c", { "x" => "urn:x" }).size,
       doc.at_xpath("//x:c", { "x" => "urn:x" }).content]
    end
    expect(take(r)).to eq([2, "1"])
  end

  it "runs XSLT, XSD, RelaxNG and Schematron inside a ractor" do
    r = Ractor.new do
      doc = Leptris::XML.parse("<r><c>hi</c></r>")
      sheet = <<~X
        <xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform" version="1.0">
        <xsl:template match="/"><out><xsl:value-of select="//c"/></out></xsl:template>
        </xsl:stylesheet>
      X
      out = Leptris::XML::XSLT.parse(sheet).apply_to(doc).to_xml
      xsd = Leptris::XML::XSD.compile(
        '<xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">' \
        '<xs:element name="r" type="xs:string"/></xs:schema>')
      rng = Leptris::XML::RelaxNG.parse(
        '<element name="r" xmlns="http://relaxng.org/ns/structure/1.0">' \
        '<text/></element>')
      sch = Leptris::XML::Schematron.parse(
        '<schema xmlns="http://purl.oclc.org/dsdl/schematron"><pattern>' \
        '<rule context="r"><assert test="c">need c</assert></rule>' \
        '</pattern></schema>')
      [out.include?("hi"), xsd.valid?(Leptris::XML.parse("<r>x</r>")),
       rng.valid?(Leptris::XML.parse("<r>x</r>")), sch.valid?(doc)]
    end
    expect(take(r)).to eq([true, true, true, true])
  end

  it "streams SAX, Recorder, Iterparse and Pull inside a ractor" do
    r = Ractor.new("<r><c/></r>") do |s|
      rec = []
      Leptris::XML::SAX::Recorder.parse(s) { |k, *| rec << k }
      itp = []
      Leptris::XML::Iterparse.parse(s) { |e| itp << e.name }
      pull = []
      Leptris::XML::Pull.parse(s) { |e| pull << e.name }
      [rec, itp, pull]
    end
    rec, itp, pull = take(r)
    expect(rec).to eq(%i[start_document start_element start_element
                         end_element end_element end_document])
    expect(itp).to eq(["c"])
    expect(pull).to include("r", "c")
  end

  it "parses HTML and HTML fragments inside a ractor" do
    r = Ractor.new do
      doc = Leptris::XML.parse_html("<p>hi</p>")
      frag = Leptris::HTML.parse_fragment("<td>cell</td>", context: :tr)
      [doc.at_css("p").content, frag.children.map(&:name)]
    end
    expect(take(r)).to eq(["hi", ["td"]])
  end

  it "builds, parses fragments and diffs inside a ractor" do
    r = Ractor.new do
      doc = Leptris::XML::Document.create
      root = doc.build { |b| b.r { b.c "x" } }
      other = Leptris::XML.parse("<r><c>x</c></r>")
      diff = Leptris::XML::Diff.identical?(other, other)
      frag = Leptris::XML::DocumentFragment.parse("<a>1</a>", other)
      desc = Leptris::XML::Descriptor.build(
        name: "r", children: [{ name: "c", kind: :scalar }])
      kind = desc.walk(Leptris::XML.parse("<r><c>hi</c></r>").root).kind
      dtd = Leptris::XML::DTD.parse("<!ELEMENT r (#PCDATA)>")
      [root.name, diff, frag.to_html, kind,
       dtd.valid?(Leptris::XML.parse("<r>x</r>"))]
    end
    expect(take(r)).to eq(["r", true, "<a>1</a>", :element, true])
  end

  it "reports capabilities from a cold worker ractor" do
    require "open3"
    ruby = File.join(RbConfig::CONFIG["bindir"],
                     RbConfig::CONFIG["ruby_install_name"])
    lib = File.expand_path("../../lib", __dir__)
    probe = <<~RUBY
      require "leptris"
      worker = Ractor.new { Leptris::XML.capabilities }
      w = worker.respond_to?(:value) ? worker.value : worker.take
      puts [w == Leptris::XML.capabilities, w[:caps].is_a?(Integer)].join(",")
    RUBY
    env = { "LEPTRIS_LIB_PATH" => ENV["LEPTRIS_LIB_PATH"] }.compact
    out, err, status = Open3.capture3(env, ruby, "-I", lib, "-e", probe)
    expect(status).to be_success, err
    expect(out.strip).to eq("true,true")
  end

  # leptris#2420: the native serialization fast paths (fast_element_xml /
  # fast_document_xml / fast_inner_xml) kept their growable scratch in
  # process statics — a data race once two Ractors serialize
  # concurrently (each has its own GVL), observed as a segfault in
  # fast_element_xml during a metanorma Ractor compile. The scratch is
  # per-Ractor now; concurrent large serializations must stay exact.
  it "serializes large documents concurrently across ractors" do
    big = lambda do |tag|
      items = (1..120).map do |i|
        "<item id='#{tag}-#{i}'><name>N#{tag}-#{i}</name>" \
          "<text>#{"x" * 64}</text></item>"
      end
      "<root>#{items.join}</root>"
    end
    docs = (1..4).map { |i| big.call(i) }
    expected = docs.map do |xml|
      root = Leptris::XML.parse(xml).root
      [root.to_xml, root.inner_html]
    end
    ractors = docs.zip(expected).map do |xml, want|
      Ractor.new(xml, want) do |src, exp|
        bad = 0
        60.times do
          root = Leptris::XML.parse(src).root
          bad += 1 unless root.to_xml == exp[0]
          bad += 1 unless root.inner_html == exp[1]
        end
        bad
      end
    end
    expect(ractors.map { |r| take(r) }).to all(eq(0))
  end
end
