# frozen_string_literal: true

require "spec_helper"
begin
  require "leptris/xml/native_layer"
rescue LoadError
end

# leptris-ruby#808: the embedded consumer-contract slots on NativeNode
# and the C walk faces built on them (define_hot_text,
# define_hot_children, define_node_set_each, serialize epoch).
# leptris-ruby#2608 adds the element-children version memo on the base
# face and the define_hot_element_children prewrapped NodeSet lane.
# These specs exercise the binding faces directly with real documents
# and real wrapper classes.
if defined?(Leptris::XML::NativeNode)
  module Embedded808
    class Context
      def initialize
        @children_generation = 0
      end

      def bump
        @children_generation += 1
      end
    end

    class NodeSet
      class << self
        attr_accessor :ruby_each_calls
      end

      attr_reader :nodes, :context, :parent_node

      def initialize(nodes, context, parent_node = nil, prewrapped: false,
                     ordered: false, wrapped: nil)
        @nodes = nodes
        @context = context
        @parent_node = parent_node
        @prewrapped = prewrapped
        @adopted_gen = nil
      end

      def each(&block)
        return to_enum(:each) unless block

        self.class.ruby_each_calls = self.class.ruby_each_calls.to_i + 1
        (@nodes || []).each(&block)
        self
      end
      alias_method :__each_ruby, :each
    end

    module Contract
      class << self
        attr_accessor :stamp, :fallback_set, :fallback_elements_set,
                      :doc_state_calls

        def reset!
          @stamp = 0
          @fallback_set = nil
          @fallback_elements_set = nil
          @doc_state_calls = 0
        end
      end
      reset!

      def doc_state_stamp
        Contract.doc_state_calls += 1
        Contract.stamp
      end

      def __children_ruby
        Contract.fallback_set
      end

      def __elements_ruby
        Contract.fallback_elements_set
      end
    end

    ELEMENT = Class.new(Leptris::XML::NativeNode) { include Contract }
    TEXT = Class.new(Leptris::XML::NativeNode) { include Contract }
    COMMENT = Class.new(Leptris::XML::NativeNode) { include Contract }
    CDATA = Class.new(Leptris::XML::NativeNode) { include Contract }
    PI = Class.new(Leptris::XML::NativeNode) { include Contract }
    KINDS = [ELEMENT, TEXT, COMMENT, CDATA, PI].freeze
  end
end

RSpec.describe "NativeNode embedded contract slots (leptris-ruby#808)",
               if: defined?(Leptris::XML::NativeNode) &&
                   Leptris::XML::NativeNode.method_defined?(:contract_prime) do
  let(:doc) { Leptris::XML::Document.parse("<r><a>one</a><b>two</b></r>") }
  let(:root) { doc.native_node }

  before do
    skip "binding lacks the embedded contract slots" unless
      defined?(Embedded808) &&
        Leptris::XML::Native.respond_to?(:define_hot_children)

    Leptris::XML::Native.define_hot_children(
      Embedded808::ELEMENT, Embedded808::NodeSet, Embedded808::Contract,
    )
    Leptris::XML::Native.define_hot_children(
      Embedded808::TEXT, Embedded808::NodeSet, Embedded808::Contract,
    )
    if Leptris::XML::Native.respond_to?(:define_hot_element_children)
      Leptris::XML::Native.define_hot_element_children(
        Embedded808::ELEMENT, Embedded808::NodeSet, Embedded808::Contract,
      )
    end
    if Leptris::XML::Native.respond_to?(:define_node_set_each)
      Leptris::XML::Native.define_node_set_each(Embedded808::NodeSet)
    end
    Embedded808::Contract.reset!
    Embedded808::NodeSet.ruby_each_calls = 0
  end

  def primed_root(ctx, adapter = :adapter)
    parsed = Leptris::XML::Document.parse(
      "<r><a>one</a><b><c>two</c></b></r>",
    )
    parsed.register_wrapper_klasses(Embedded808::KINDS)
    wrapper = Embedded808::ELEMENT.from(parsed, parsed.native_node)
    wrapper.contract_prime(ctx, adapter)
    [parsed, wrapper]
  end

  def primed_element_root(ctx, xml, adapter = :adapter)
    parsed = Leptris::XML::Document.parse(xml)
    parsed.register_wrapper_klasses(Embedded808::KINDS)
    wrapper = Embedded808::ELEMENT.from(parsed, parsed.native_node)
    wrapper.contract_prime(ctx, adapter)
    [parsed, wrapper]
  end

  describe "contract_* slots" do
    it "round-trips the contract state through the C struct" do
      expect(root.contract_primed?).to be(false)
      expect(root.contract_context).to be_nil
      expect(root.contract_native).to be_nil

      root.contract_prime(doc, Leptris::XML::Native)
      expect(root.contract_primed?).to be(true)
      expect(root.contract_native).to equal(root)
      expect(root.contract_context).to equal(doc)
      expect(root.contract_adapter).to equal(Leptris::XML::Native)

      root.contract_node_type_set(:element)
      expect(root.contract_node_type).to eq(:element)
      root.contract_parent_set(doc)
      expect(root.contract_parent).to equal(doc)
      root.contract_stamp_set(12)
      expect(root.contract_stamp).to eq(12)
      children = []
      root.contract_children_set(children)
      expect(root.contract_children).to equal(children)
      root.contract_children_gen_set(3)
      expect(root.contract_children_gen).to eq(3)

      root.contract_parent_set(nil)
      expect(root.contract_parent).to be_nil
      root.contract_children_set(nil)
      expect(root.contract_children).to be_nil
      root.contract_stamp_set(nil)
      expect(root.contract_stamp).to be_nil
    end

    it "marks slot-held values for the GC" do
      root.contract_prime(doc, Leptris::XML::Native)
      payload = Array.new(8) { |i| +"slot-payload-#{i}" }
      root.contract_children_set(payload)
      root.contract_stamp_set(+"stamp-#{'x' * 32}")
      root.contract_parent_set(doc)
      payload = nil
      GC.start(full_mark: true, immediate_sweep: true)
      expect(root.contract_children).to eq(
        Array.new(8) { |i| "slot-payload-#{i}" },
      )
      expect(root.contract_stamp).to eq("stamp-#{'x' * 32}")
      expect(root.contract_parent).to equal(doc)
    end
  end

  describe "define_hot_text" do
    before do
      skip "binding lacks define_hot_text" unless
        Leptris::XML::Native.respond_to?(:define_hot_text)
    end

    let(:hot_class) do
      fallback = Module.new do
        def __text_ruby
          "ruby:#{text_read}"
        end
      end
      Class.new(Leptris::XML::NativeNode) { include fallback }.tap do |klass|
        Leptris::XML::Native.define_hot_text(klass)
      end
    end

    it "serves marker-free UTF-8 element text straight from C" do
      parsed = Leptris::XML::Document.parse("<r><a>hello</a>tail</r>")
      node = hot_class.from(parsed, parsed.native_node)
      expect(node.text).to eq("hellotail")
    end

    it "delegates marker-bearing content to the Ruby contract" do
      parsed = Leptris::XML::Document.parse("<r><a>x\u{FFFC}\u{FEFF}y</a></r>")
      node = hot_class.from(parsed, parsed.native_node)
      expect(node.text).to eq("ruby:x\u{FFFC}\u{FEFF}y")
    end

    it "delegates the literal &#xFFFC; spelling to the Ruby contract" do
      parsed = Leptris::XML::Document.parse("<r><a>x&amp;#xFFFC;y</a></r>")
      node = hot_class.from(parsed, parsed.native_node)
      expect(node.text).to eq("ruby:x&#xFFFC;y")
    end
  end

  describe "define_hot_children" do
    it "builds a prewrapped NodeSet, primes children, and memoizes per generation" do
      ctx = Embedded808::Context.new
      _parsed, wrapper = primed_root(ctx)
      set = wrapper.children
      expect(set).to be_a(Embedded808::NodeSet)
      expect(set.context).to equal(ctx)
      expect(set.parent_node).to equal(wrapper)
      expect(set.nodes.map(&:name)).to eq(%w[a b])
      expect(wrapper.children).to equal(set)

      a = set.nodes[0]
      expect(a.contract_primed?).to be(true)
      expect(a.contract_native).to equal(a)
      expect(a.contract_context).to equal(ctx)
      expect(a.contract_adapter).to eq(:adapter)
      expect(a.contract_parent).to equal(wrapper)
      expect(a.contract_stamp).to eq(0)

      b = set.nodes[1]
      expect(b.contract_parent).to equal(wrapper)
      nested = b.children
      expect(nested.nodes.map(&:name)).to eq(["c"])
      expect(nested.parent_node).to equal(b)
      expect(b.contract_children_gen).to eq(0)

      calls = Embedded808::Contract.doc_state_calls
      expect(wrapper.children).to equal(set)
      expect(Embedded808::Contract.doc_state_calls).to eq(calls)

      ctx.bump
      rebuilt = wrapper.children
      expect(rebuilt).not_to equal(set)
      expect(Embedded808::Contract.doc_state_calls).to be > calls
      expect(rebuilt.nodes.map(&:name)).to eq(%w[a b])
      expect(rebuilt.parent_node).to equal(wrapper)
    end

    it "re-resolves an inherited stamp when the serialize epoch advances" do
      ctx = Embedded808::Context.new
      _parsed, wrapper = primed_root(ctx)
      set = wrapper.children
      b = set.nodes[1]
      calls = Embedded808::Contract.doc_state_calls
      Leptris::XML::Native.bump_serialize_epoch
      nested = b.children
      expect(nested.nodes.map(&:name)).to eq(["c"])
      expect(Embedded808::Contract.doc_state_calls).to eq(calls + 1)
    end

    it "delegates to __children_ruby for entity stamps and unprimed nodes" do
      ctx = Embedded808::Context.new
      _parsed, wrapper = primed_root(ctx)
      fallback = Embedded808::NodeSet.new([], ctx)
      Embedded808::Contract.fallback_set = fallback
      Embedded808::Contract.stamp = 2 # entity-bearing bit
      expect(wrapper.children).to equal(fallback)

      Embedded808::Contract.stamp = 0
      fresh_doc = Leptris::XML::Document.parse("<r><x/></r>")
      fresh = Embedded808::ELEMENT.from(fresh_doc, fresh_doc.native_node)
      expect(fresh.contract_primed?).to be(false)
      expect(fresh.children).to equal(fallback)
    end
  end

  describe "define_node_set_each" do
    before do
      skip "binding lacks define_node_set_each" unless
        Leptris::XML::Native.respond_to?(:define_node_set_each)
    end

    it "serves the prewrapped adopted path in C and forwards other shapes" do
      ctx = Embedded808::Context.new
      _parsed, wrapper = primed_root(ctx)
      set = wrapper.children
      rows = set.nodes

      Embedded808::NodeSet.ruby_each_calls = 0
      seen = []
      returned = set.each { |row| seen << row }
      expect(returned).to equal(set)
      expect(seen).to eq(rows)
      expect(Embedded808::NodeSet.ruby_each_calls).to eq(0)

      enum = set.each
      expect(enum).to be_a(Enumerator)
      expect(enum.to_a).to eq(rows)
      expect(Embedded808::NodeSet.ruby_each_calls).to eq(0)

      expect(set.each { |_row| break :stopped }).to eq(:stopped)
      expect(Embedded808::NodeSet.ruby_each_calls).to eq(0)

      ctx.bump
      stale = []
      set.each { |row| stale << row }
      expect(stale).to eq(rows)
      expect(Embedded808::NodeSet.ruby_each_calls).to eq(1)

      plain = Embedded808::NodeSet.new(rows, ctx)
      Embedded808::NodeSet.ruby_each_calls = 0
      expect(plain.each.to_a).to eq(rows)
      expect(Embedded808::NodeSet.ruby_each_calls).to eq(1)
    end
  end

  describe "element_children version memo (#2608)" do
    let(:mixed_doc) do
      Leptris::XML::Document.parse(
        "<r>lead<a>one</a><!--note--><b><c>two</c></b>tail</r>",
      )
    end

    it "filters mixed content to element rows and memoizes per document version" do
      root = mixed_doc.native_node
      first = root.element_children
      expect(first.map(&:name)).to eq(%w[a b])
      expect(first).to all(be_a(Leptris::XML::NativeNode))
      expect(first.map(&:node_type)).to eq(%i[element element])
      expect(root.element_children).to equal(first)
    end

    it "invalidates the memo when the document version advances" do
      root = mixed_doc.native_node
      first = root.element_children
      expect(first.map(&:name)).to eq(%w[a b])

      root.add_child(mixed_doc.native_create_element("c"))
      second = root.element_children
      expect(second).not_to equal(first)
      expect(second.map(&:name)).to eq(%w[a b c])
      expect(root.element_children).to equal(second)
    end

    it "shares the children memo object when every child is an element" do
      doc = Leptris::XML::Document.parse("<r><a/><b/></r>")
      root = doc.native_node
      kids = root.children
      elems = root.element_children
      expect(elems).to equal(kids)
      expect(root.children).to equal(kids)
    end

    it "reuses an already-memoized children list with the same wrapper identity" do
      root = mixed_doc.native_node
      kids = root.children
      elems = root.element_children
      elem_kids = kids.select { |k| k.node_type == :element }
      expect(elems.map(&:address)).to eq(elem_kids.map(&:address))
      expect(elems[0]).to equal(elem_kids[0])
      expect(elems).not_to equal(kids)
    end

    it "primes every element's element list in one subtree traversal on a registered document" do
      parsed = Leptris::XML::Document.parse(
        "<r>t<a>one</a><b><c>two</c></b></r>",
      )
      parsed.register_wrapper_klasses(Embedded808::KINDS)
      root = parsed.native_node
      first = root.element_children
      expect(first.map(&:name)).to eq(%w[a b])
      expect(first).to all(be_a(Embedded808::ELEMENT))
      expect(root.element_children).to equal(first)
      # the element-only prime skips non-element children entirely
      expect(parsed.native_cache.values.map(&:node_type).uniq)
        .to eq([:element])

      b = first[1]
      base_face = Leptris::XML::NativeNode.instance_method(:element_children)
      nested = base_face.bind_call(b)
      expect(nested.map(&:name)).to eq(["c"])
      expect(base_face.bind_call(b)).to equal(nested)
    end
  end

  describe "define_hot_element_children (#2608)" do
    before do
      skip "binding lacks define_hot_element_children" unless
        Leptris::XML::Native.respond_to?(:define_hot_element_children)
    end

    let(:mixed_xml) do
      "<r>lead<a>one</a><!--note--><b><c>two</c></b>tail</r>"
    end

    it "builds a prewrapped NodeSet of element children, primes slots, and memoizes per generation" do
      ctx = Embedded808::Context.new
      _parsed, wrapper = primed_element_root(ctx, mixed_xml)
      set = wrapper.elements
      expect(set).to be_a(Embedded808::NodeSet)
      expect(set.context).to equal(ctx)
      expect(set.parent_node).to equal(wrapper)
      expect(set.nodes.map(&:name)).to eq(%w[a b])
      expect(set.nodes).to all(be_a(Embedded808::ELEMENT))
      expect(wrapper.elements).to equal(set)
      expect(wrapper.element_children).to equal(set)

      a = set.nodes[0]
      expect(a.contract_primed?).to be(true)
      expect(a.contract_native).to equal(a)
      expect(a.contract_context).to equal(ctx)
      expect(a.contract_adapter).to eq(:adapter)
      expect(a.contract_parent).to equal(wrapper)
      expect(a.contract_stamp).to eq(0)

      b = set.nodes[1]
      expect(b.contract_primed?).to be(true)
      expect(b.contract_parent).to equal(wrapper)
      nested = b.elements
      expect(nested.nodes.map(&:name)).to eq(["c"])
      expect(nested.parent_node).to equal(b)
      expect(nested.nodes.first.contract_parent).to equal(b)
      expect(nested.nodes.first.contract_context).to equal(ctx)

      calls = Embedded808::Contract.doc_state_calls
      expect(wrapper.elements).to equal(set)
      expect(Embedded808::Contract.doc_state_calls).to eq(calls)

      Embedded808::NodeSet.ruby_each_calls = 0
      seen = []
      expect(set.each { |row| seen << row }).to equal(set)
      expect(seen).to eq(set.nodes)
      expect(Embedded808::NodeSet.ruby_each_calls).to eq(0)

      ctx.bump
      rebuilt = wrapper.elements
      expect(rebuilt).not_to equal(set)
      expect(Embedded808::Contract.doc_state_calls).to be > calls
      expect(rebuilt.nodes.map(&:name)).to eq(%w[a b])
      expect(rebuilt.parent_node).to equal(wrapper)
    end

    it "shares the parent's resolved stamp with the children face" do
      ctx = Embedded808::Context.new
      _parsed, wrapper = primed_element_root(ctx, mixed_xml)
      children_set = wrapper.children
      calls = Embedded808::Contract.doc_state_calls
      set = wrapper.elements
      expect(set).not_to equal(children_set)
      expect(set.nodes.map(&:name)).to eq(%w[a b])
      expect(Embedded808::Contract.doc_state_calls).to eq(calls)
      expect(wrapper.children).to equal(children_set)
      expect(wrapper.elements).to equal(set)
    end

    it "keeps the memoized NodeSet and rows alive across GC" do
      ctx = Embedded808::Context.new
      _parsed, wrapper = primed_element_root(ctx, mixed_xml)
      set = wrapper.elements
      rows = set.nodes
      set = nil
      rows = nil
      3.times { GC.start(full_mark: true, immediate_sweep: true) }
      again = wrapper.elements
      expect(again).to be_a(Embedded808::NodeSet)
      expect(again.nodes.map(&:name)).to eq(%w[a b])
      expect(again.parent_node).to equal(wrapper)
    end

    it "re-resolves an inherited stamp when the serialize epoch advances" do
      ctx = Embedded808::Context.new
      _parsed, wrapper = primed_root(ctx)
      set = wrapper.elements
      b = set.nodes[1]
      calls = Embedded808::Contract.doc_state_calls
      Leptris::XML::Native.bump_serialize_epoch
      nested = b.elements
      expect(nested.nodes.map(&:name)).to eq(["c"])
      expect(Embedded808::Contract.doc_state_calls).to eq(calls + 1)
    end

    it "delegates to __elements_ruby for entity stamps and unprimed nodes" do
      ctx = Embedded808::Context.new
      _parsed, wrapper = primed_element_root(ctx, mixed_xml)
      fallback = Embedded808::NodeSet.new([], ctx)
      Embedded808::Contract.fallback_elements_set = fallback
      Embedded808::Contract.stamp = 2 # entity-bearing bit
      expect(wrapper.elements).to equal(fallback)
      expect(wrapper.element_children).to equal(fallback)

      Embedded808::Contract.stamp = 0
      fresh_doc = Leptris::XML::Document.parse("<r><x/></r>")
      fresh = Embedded808::ELEMENT.from(fresh_doc, fresh_doc.native_node)
      expect(fresh.contract_primed?).to be(false)
      expect(fresh.elements).to equal(fallback)
    end

    it "delegates when a child row is not a contract wrapper" do
      ctx = Embedded808::Context.new
      parsed = Leptris::XML::Document.parse("<r><a/></r>")
      bare = Class.new(Leptris::XML::NativeNode)
      parsed.register_wrapper_klasses([bare])
      wrapper = Embedded808::ELEMENT.from(parsed, parsed.native_node)
      wrapper.contract_prime(ctx, :adapter)
      fallback = Embedded808::NodeSet.new([], ctx)
      Embedded808::Contract.fallback_elements_set = fallback
      expect(wrapper.elements).to equal(fallback)
    end

    it "rejects invalid contract classes at define time" do
      expect do
        Leptris::XML::Native.define_hot_element_children(
          Object, Embedded808::NodeSet, Embedded808::Contract,
        )
      end.to raise_error(TypeError)
      expect do
        Leptris::XML::Native.define_hot_element_children(
          Embedded808::ELEMENT, Embedded808::Contract, Embedded808::Contract,
        )
      end.to raise_error(TypeError)
      expect do
        Leptris::XML::Native.define_hot_element_children(
          Embedded808::ELEMENT, Embedded808::NodeSet, "not-a-module",
        )
      end.to raise_error(TypeError)
    end
  end

  describe "serialize epoch" do
    before do
      skip "binding lacks the serialize epoch" unless
        Leptris::XML::Native.respond_to?(:bump_serialize_epoch)
    end

    it "increments and returns the new epoch" do
      epoch = Leptris::XML::Native.serialize_epoch
      expect(Leptris::XML::Native.bump_serialize_epoch).to eq(epoch + 1)
      expect(Leptris::XML::Native.serialize_epoch).to eq(epoch + 1)
    end
  end
end
