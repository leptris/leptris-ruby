# frozen_string_literal: true

require "spec_helper"

# TEMPORARY diagnostic for the Windows allocation-gate failures on #813.
RSpec.describe "DIAG bulk_xpath windows" do
  it "compares cold and warm bulk_xpath on compiled-eval results" do
    doc = Leptris::XML.parse("<r>" + "<item id='i'>v</item>" * 400 + "</r>")
    compiled = Leptris::XML::XPath.compile("//item")

    # cold: fresh doc, first bulk call
    p1 = compiled.eval_ptrs(doc.c_ptr, nil)
    c1 = Leptris::XML::FFI.leptris_xpath_result_count(p1)
    k1 = (0...c1).map { |i| Leptris::XML::FFI.leptris_xpath_result_node_kind(p1, i) }.tally
    b1 = Leptris::XML::Native.bulk_xpath(doc, p1.to_i)
    i1 = { cnt: c1, kinds: k1, nil: b1.nil?, len: b1 && b1.length,
           ptr_class: p1.class.name, to_i_eq: (p1.to_i == p1.address) }
    Leptris::XML::FFI.leptris_xpath_result_free(p1)

    # warm: cache now holds the 400 wrappers
    doc.xpath("//item").to_a # warm
    GC.start
    s0 = GC.stat(:total_allocated_objects)
    p2 = compiled.eval_ptrs(doc.c_ptr, nil)
    c2 = Leptris::XML::FFI.leptris_xpath_result_count(p2)
    k2 = (0...c2).map { |i| Leptris::XML::FFI.leptris_xpath_result_node_kind(p2, i) }.tally
    b2 = Leptris::XML::Native.bulk_xpath(doc, p2.to_i)
    s1 = GC.stat(:total_allocated_objects)
    i2 = { cnt: c2, kinds: k2, nil: b2.nil?, len: b2 && b2.length,
           alloc: s1 - s0, first_class: b2 && b2.first.class.name }
    Leptris::XML::FFI.leptris_xpath_result_free(p2)

    # each on a fresh set
    GC.start
    t0 = GC.stat(:total_allocated_objects)
    set = doc.xpath("//item")
    t1 = GC.stat(:total_allocated_objects)
    set.each { |_| }
    t2 = GC.stat(:total_allocated_objects)
    i3 = { set_alloc: t1 - t0, each_alloc: t2 - t1 }

    raise({ cold: i1, warm: i2, each: i3 }.inspect)
  end
end
