# frozen_string_literal: true

require "open3"
require "spec_helper"

begin
  require "leptris/xml/native_layer"
rescue LoadError
  RSpec.describe "native face coverage (#787)" do
    it "requires the compiled native bundle" do
      pending "native bundle not vendored in this install"
      raise
    end
  end
  return
end

RSpec.describe "native face coverage (#787)" do
  PORTED_NATIVE_METHODS_787 = %i[
    last_error node_type node_parent node_next_sibling node_previous_sibling
    node_first_child document_root freeze_document free_document result_type
    result_count result_boolean result_number result_string result_free
    result_at fast_namespace fast_namespace_definitions
    fast_document_xml_ext fast_element_xml_ext fast_element_html
    fast_document_html
  ].freeze

  # Same operations across both lanes: the binding transcript must be
  # byte-identical whether the compiled native face or the portable
  # FFI fallback answers.
  PROBE_787 = <<~RUBY.freeze
    require "leptris"
    native = defined?(Leptris::XML::Native) ? "yes" : "no"
    doc = Leptris::XML::Document.parse(
      %q{<r xmlns:p="urn:p" p:a="1" id="0"><a id="1">t</a><b/></r>})
    root = doc.root
    a, b = root.element_children.to_a
    out = []
    out << root.name
    out << [a.parent.equal?(root), a.next_sibling.equal?(b),
            b.previous_sibling.equal?(a), root.child.equal?(a),
            a.type].inspect
    out << [root["p:a"], root.namespace&.href,
            root.namespace_definitions.map { |n| [n.prefix, n.href] }].inspect
    out << [a.each_attribute.map { |x| [x.name, x.value] },
            a.keys, a.values].inspect
    out << doc.node.type.inspect
    out << [doc.xpath("count(//a)"), doc.xpath("string(//a)"),
            doc.xpath("boolean(//b)")].inspect
    out << doc.xpath("//a").length
    out << [doc.xpath("//a").first.name, doc.xpath("//a").first.content].inspect
    out << doc.xpath("//@id").first.then { |n| [n.name, n.value] }.inspect
    out << doc.xpath("(1, 2)").map(&:content).inspect
    out << doc.xpath("//a").each.map(&:name).inspect
    d2 = Leptris::XML::Document.parse("<r><a/><b>x</b></r>")
    built = d2.create_element("x")
    out << [built.name, built.content, d2.create_text_node("tt").content].inspect
    out << d2.to_xml(indent: 2, indent_text: "\\t").inspect
    out << d2.to_xml(indent_text: true).inspect
    out << d2.root.element_children.first.to_xml(expand_empty: true).inspect
    h = Leptris::XML.parse_html("<p>x</p>")
    out << h.to_html.inspect
    out << h.to_html(indent: 2).inspect
    out << h.root.to_html.inspect
    d3 = Leptris::XML::Document.parse("<r/>", readonly: true)
    out << d3.readonly?.inspect
    d3.free
    out << d3.freed?.inspect
    begin
      Leptris::XML::XPath.compile("///")
    rescue Leptris::XML::XPathError => e
      out << e.message
    end
    puts (out + ["native=\#{native}"]).join("\\n")
  RUBY

  # Falsifiability: the native lane must answer every ported operation
  # without touching the FFI functions the port replaced. A regression
  # that routes a hot path back across FFI trips the watch list.
  WATCH_LIST_787 = %i[
    leptris_last_error leptris_xpath_result_type leptris_xpath_result_count
    leptris_xpath_result_boolean leptris_xpath_result_number
    leptris_xpath_result_string leptris_xpath_result_free
    leptris_xpath_result_get_node leptris_xpath_result_node_kind
    leptris_xpath_result_node_name leptris_xpath_result_node_value
    leptris_xpath_result_node_owner leptris_node_parent
    leptris_node_next_sibling leptris_node_previous_sibling
    leptris_node_get_type leptris_node_first_child leptris_document_root
    leptris_document_freeze leptris_document_free leptris_document_unabsorb
    leptris_element_attribute leptris_element_name leptris_element_text
    leptris_element_prefix leptris_element_namespace
    leptris_element_namespace_count leptris_element_namespace_decl_prefix
    leptris_element_namespace_decl_uri leptris_element_first_attribute
    leptris_attribute_get_name leptris_attribute_get_value
    leptris_attribute_next leptris_document_serialize_ext_sized
    leptris_element_serialize_ext_sized leptris_element_serialize_ext
    leptris_document_serialize_html leptris_free_string
    leptris_text_node_get_content
  ].freeze

  NATIVE_ONLY_PROBE_787 = <<~RUBY.freeze
    require "leptris"
    WATCH = #{WATCH_LIST_787.inspect}
    $hits = []
    mod = Module.new do
      WATCH.each do |name|
        define_method(name) do |*args, **kw, &blk|
          $hits << name
          super(*args, **kw, &blk)
        end
      end
    end
    Leptris::XML::FFI.singleton_class.prepend(mod)

    doc = Leptris::XML::Document.parse(
      %q{<r xmlns:p="urn:p" p:a="1" id="0"><a id="1">t</a><b/></r>},
      readonly: true)
    root = doc.root
    a, b = root.element_children.to_a
    a.parent
    a.next_sibling
    b.previous_sibling
    root.child
    a.type
    root["p:a"]
    root.namespace
    root.namespace_definitions
    a.each_attribute.to_a
    a.keys
    a.values
    doc.node.type
    doc.xpath("count(//a)")
    doc.xpath("string(//a)")
    doc.xpath("boolean(//b)")
    doc.xpath("//a").length
    doc.xpath("//a").first.then { |n| [n.name, n.content] }
    doc.xpath("//@id").first.value
    doc.xpath("(1, 2)").map(&:content)
    doc.xpath("//a").each { |n| n.name }
    d2 = Leptris::XML::Document.parse("<r><a/><b>x</b></r>")
    built = d2.create_element("x")
    built.name
    built.content
    d2.create_text_node("tt").content
    d2.to_xml(indent: 2, indent_text: "\\t")
    d2.to_xml(indent_text: true)
    d2.root.element_children.first.to_xml(expand_empty: true)
    h = Leptris::XML.parse_html("<p>x</p>")
    h.to_html
    h.to_html(indent: 2)
    h.root.to_html
    begin
      Leptris::XML::XPath.compile("///")
    rescue Leptris::XML::XPathError
    end
    doc.free

    abort "FFI crossings: \#{$hits.uniq.inspect}" unless $hits.empty?
    puts "native-only"
  RUBY

  def run_probe(source, no_native: false)
    lib = File.expand_path("../../lib", __dir__)
    env = { "LEPTRIS_LIB_PATH" => ENV["LEPTRIS_LIB_PATH"] }
    env["LEPTRIS_NO_NATIVE"] = no_native ? "1" : nil
    out, err, status = Open3.capture3(env, RbConfig.ruby, "-I", lib,
                                      "-e", source)
    raise "probe failed (no_native=#{no_native}): #{err}" unless status.success?

    out
  end

  it "exposes every ported direct-ABI method on the native module" do
    expect(defined?(Leptris::XML::NATIVE_FAST)).to eq("constant")
    PORTED_NATIVE_METHODS_787.each do |name|
      expect(Leptris::XML::Native).to respond_to(name)
    end
  end

  it "serves node navigation, namespaces and attributes through the native face" do
    doc = Leptris::XML::Document.parse(
      %q{<r xmlns:p="urn:p" p:a="1" id="0"><a id="1">t</a><b/></r>})
    root = doc.root
    a, b = root.element_children.to_a
    expect(root.name).to eq("r")
    expect(a.parent).to equal(root)
    expect(a.next_sibling).to equal(b)
    expect(b.previous_sibling).to equal(a)
    expect(root.child).to equal(a)
    expect(a.type).to eq(Leptris::XML::FFI::NODE_ELEMENT)
    expect(root["p:a"]).to eq("1")
    expect(root.namespace_definitions.map { |ns| [ns.prefix, ns.href] })
      .to eq([["p", "urn:p"]])
    expect(a.each_attribute.map { |x| [x.name, x.value] })
      .to eq([["id", "1"]])
    expect(a.keys).to eq(["id"])
    expect(a.values).to eq(["1"])
  end

  it "serves xpath result scalars, counts and rows through the native face" do
    doc = Leptris::XML::Document.parse(
      %q{<r id="0"><a id="1">t</a><b/></r>})
    a = doc.root.element_children.first
    expect(doc.xpath("count(//a)")).to eq(1.0)
    expect(doc.xpath("string(//a)")).to eq("t")
    expect(doc.xpath("boolean(//b)")).to be(true)
    set = doc.xpath("//a")
    expect(set.length).to eq(1)
    expect(set.first).to equal(a)
    expect(set.first.content).to eq("t")
    expect(doc.xpath("//@id").first.then { |n| [n.name, n.value] })
      .to eq(["id", "0"])
    expect(doc.xpath("(1, 2)").map(&:content)).to eq(["1", "2"])
    expect(doc.xpath("//a").each.map(&:name)).to eq(["a"])
  end

  it "serves the serialization option faces through the native face" do
    doc = Leptris::XML::Document.parse("<r><a/><b>x</b></r>")
    expect(doc.to_xml(indent: 2, indent_text: "\t")).to include("\t\t<a/>")
    expect(doc.to_xml(indent_text: true)).to include("<b>x</b>")
    expect(doc.root.element_children.first.to_xml(expand_empty: true))
      .to eq("<a></a>")
    html = Leptris::XML.parse_html("<p>x</p>")
    expect(html.to_html).to eq("<html><body><p>x</p></body></html>")
    expect(html.to_html(indent: 2)).to include("\n  <body>")
    expect(html.root.to_html).to eq("<html><body><p>x</p></body></html>")
  end

  it "answers last_error from the native face on a compile failure" do
    expect { Leptris::XML::XPath.compile("///") }
      .to raise_error(Leptris::XML::XPathError, /\Ainvalid expression: /)
  end

  it "frees through the native face and keeps the freed contract" do
    doc = Leptris::XML::Document.parse("<r/>", readonly: true)
    expect(doc.readonly?).to be(true)
    doc.free
    expect(doc.freed?).to be(true)
    expect { doc.root }.to raise_error(Leptris::XML::UseAfterFreeError)
  end

  it "answers identically on the native and FFI-only lanes" do
    native = run_probe(PROBE_787)
    ffi = run_probe(PROBE_787, no_native: true)
    expect(native.lines.last.strip).to eq("native=yes")
    expect(ffi.lines.last.strip).to eq("native=no")
    expect(ffi.lines[0...-1]).to eq(native.lines[0...-1])
  end

  it "keeps the ported operations off the FFI surface on the native lane" do
    # The probe prepends the watch list onto Leptris::XML::FFI, which
    # ffi.rb freezes on aarch64-mingw-ucrt (Library#freeze — the Ractor
    # redemption path for ffi's un-shareable Proc wrappers there). No
    # probe can be installed on a frozen module: skip explicitly, naming
    # the configuration (same contract as recover_fast_path_spec).
    if Leptris::XML::FFI.frozen? || Leptris::XML::FFI.singleton_class.frozen?
      skip "FFI surface watch skipped: Leptris::XML::FFI is frozen in " \
           "this configuration (ffi.rb — Library#freeze on " \
           "aarch64-mingw-ucrt), so the watch list cannot be prepended"
    end
    expect(run_probe(NATIVE_ONLY_PROBE_787).strip).to eq("native-only")
  end
end
