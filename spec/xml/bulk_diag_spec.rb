# frozen_string_literal: true

require "spec_helper"

# TEMPORARY diagnostic for the Windows allocation-gate failures on #813.
RSpec.describe "DIAG bulk_xpath windows" do
  it "breaks down the per-call allocations" do
    doc = Leptris::XML.parse("<r>" + "<item id='i'>v</item>" * 400 + "</r>")
    3.times { doc.xpath("//item").each { |_| } }
    GC.start
    s0 = GC.stat(:total_allocated_objects)
    set = doc.xpath("//item")
    s1 = GC.stat(:total_allocated_objects)
    set.each { |_| }
    s2 = GC.stat(:total_allocated_objects)
    set2 = doc.xpath("//item")
    s3 = GC.stat(:total_allocated_objects)
    arr = set2.to_a
    s4 = GC.stat(:total_allocated_objects)
    a = doc.xpath("//item").to_a.first
    info = {
      xpath_alloc: s1 - s0,
      each_alloc: s2 - s1,
      xpath2_alloc: s3 - s2,
      to_a_alloc: s4 - s3,
      len: arr.length,
      first_class: arr.first.class.name,
      same: a.equal?(arr.first),
      same2: doc.xpath("//item").to_a.first.equal?(a)
    }
    raise info.inspect
  end
end
