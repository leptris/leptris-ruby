# frozen_string_literal: true

require "spec_helper"

# leptris-ruby#631 / #808 — the subtree prime fills name +
# children memos; attribute packets and leaf contents hydrate on
# FIRST READ (#808: the eager prime hydrated them ahead of any
# read, charging every cold walk thousands of unused strings).
# The attribute_pairs face keeps its cache-first read and its
# write-back (cold captures memoize on first call too), and
# nn_content memoizes leaf content on first read. The memo
# identity is the falsifiable proof: repeat reads answer the SAME
# Ruby object only when a memo serves them.
RSpec.describe "leptris hydrated walk (read-time memo)" do
  let(:xml) do
    '<root a="1" b="2"><child x="y">text here</child>' \
      '<other/><!-- note --></root>'
  end

  def registered_doc
    doc = Leptris::XML.parse(xml)
    doc.register_wrapper_klasses(
      [Leptris::XML::NativeNode, nil, nil, nil, nil]
    )
    doc.native_node.children # the prime crossing
    doc
  end

  it "memoizes attribute_pairs on first read (same object on repeat reads)" do
    doc = registered_doc
    addr = doc.native_node.children.first.address
    a1 = Leptris::XML::Native.attribute_pairs(doc, addr)
    a2 = Leptris::XML::Native.attribute_pairs(doc, addr)
    expect(a1).to eq(["x", "y"])
    expect(a1).to equal(a2)
  end

  it "answers the root's own packet shape at depth one (on-demand capture)" do
    doc = registered_doc
    addr = doc.native_node.address
    expect(Leptris::XML::Native.attribute_pairs(doc, addr))
      .to eq(["a", "1", "b", "2"])
  end

  it "retires the hydration on mutation (fresh capture, correct values)" do
    doc = registered_doc
    elem = doc.native_node.children.first
    elem.set_attribute("x", "z")
    fresh = Leptris::XML::Native.attribute_pairs(doc, elem.address)
    expect(fresh).to eq(["x", "z"])
    again = Leptris::XML::Native.attribute_pairs(doc, elem.address)
    expect(fresh).to equal(again) # the write-back memoizes the capture
  end

  it "keeps cold (non-registered) documents correct" do
    doc = Leptris::XML.parse(xml)
    addr = doc.native_node.children.first.address
    expect(Leptris::XML::Native.attribute_pairs(doc, addr)).to eq(["x", "y"])
  end

  it "answers leaf content on first read and memoizes it" do
    doc = registered_doc
    text = doc.native_node.children.first.children.first
    first = text.content
    expect(first).to eq("text here")
    expect(text.content).to equal(first)
  end

  it "does not hydrate attribute packets or leaf content during the prime" do
    # leptris-ruby#808: eager shape-(b) hydration paid 1,501 attr
    # arrays + 3,000 attr value strings + 1,200 leaf content
    # strings (~5,700 allocations) on every cold walk of a
    # 300-record catalog — work the walk+read / children rows never
    # read. The prime keeps only wrappers, children arrays and
    # interned names.
    catalog = "<catalog>" + (0...100).map { |i|
      "<record id='r#{i}' kind='k'><field name='f' unit='u'>" \
        "value #{i}</field></record>"
    }.join + "</catalog>"
    doc = Leptris::XML.parse(catalog)
    doc.register_wrapper_klasses(
      [Leptris::XML::NativeNode, nil, nil, nil, nil]
    )
    GC.start
    before = GC.stat(:total_allocated_objects)
    doc.native_node.children # the prime crossing
    allocated = GC.stat(:total_allocated_objects) - before
    # pre-#808: 1,212 (wrappers + children + attr packets + leaf
    # content). post: 509 (wrappers + children arrays + names).
    # Windows: every identity-cache key ULL2NUM(address) is a Bignum
    # there (RUBY_FIXNUM_MAX is LONG_MAX/2 with a 32-bit long, 2^30-1)
    # — ~505 keys on this fixture, so post-#808 reads 1,014 and
    # pre-#808 would be ~1,717. The bound stays falsifiable on both.
    limit = Gem.win_platform? ? 1100 : 700
    expect(allocated).to be < limit
  end
end
